import SwiftUI
import Foundation
import PhotosUI
import UIKit
import Vision

private let quickAddBaseURL = "https://tasks.suixietai.dpdns.org"
private let quickAddAccent = Color(red: 0.29, green: 0.44, blue: 1.0)
private let quickAddMaxImages = 3
private let quickAddMaxPayloadLength = 780

/// 原生「快速记一条」页：一打开 App（或回到前台）就弹出并自动聚焦键盘。
/// 说一句话交给 AI 创建任务；如果 AI 觉得信息不够，会像 Planner 一样给出 1~3 道追问，
/// 用左右箭头逐题切换，可以点选项或自由输入，全部答完统一提交；必要时还会继续下一轮追问。
struct QuickAddView: View {
    let onSaved: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var text = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var conversation: [QuickAddMessage] = []
    @State private var history: [QuickAddHistoryMessage] = []
    @State private var originalRequest = ""
    @State private var roundQuestions: [QuickAddQuestion] = []
    @State private var currentQuestionIndex = 0
    @State private var freeAnswers: [UUID: String] = [:]
    @State private var selectedOptions: [UUID: QuickAddOption] = [:]
    @State private var clarifyRound = 0
    @State private var attachments: [QuickAddImageAttachment] = []
    @State private var photoPickerItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showCameraPicker = false
    @State private var editingAttachmentTarget: QuickAddAttachmentEditorTarget?
    @FocusState private var inputFocused: Bool

    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var inClarify: Bool {
        !roundQuestions.isEmpty
    }

    private var currentQuestion: QuickAddQuestion? {
        guard roundQuestions.indices.contains(currentQuestionIndex) else { return nil }
        return roundQuestions[currentQuestionIndex]
    }

    private var hasNextQuestion: Bool {
        currentQuestionIndex < roundQuestions.count - 1
    }

    private var allQuestionsAnswered: Bool {
        guard !roundQuestions.isEmpty else { return false }
        return roundQuestions.allSatisfy { !answerValue(for: $0).isEmpty }
    }

    private var currentAnswerIsEmpty: Bool {
        guard let question = currentQuestion else { return true }
        return answerValue(for: question).isEmpty
    }

    private var inputPlaceholder: String {
        if inClarify {
            if let question = currentQuestion, question.options.isEmpty {
                return "输入第 \(currentQuestionIndex + 1) 题的回答…"
            }
            return "输入第 \(currentQuestionIndex + 1) 题的回答，或直接点选项…"
        }
        return "比如：明天下午三点交周报"
    }

    private var inputSubmitLabel: SubmitLabel {
        if inClarify && hasNextQuestion { return .next }
        return .send
    }

    private var primaryDisabled: Bool {
        isSubmitting || isProcessingRoundImages || (!allQuestionsAnswered && currentAnswerIsEmpty)
    }

    private var activeQuestionID: UUID? {
        inClarify ? currentQuestion?.id : nil
    }

    private var currentAttachments: [QuickAddImageAttachment] {
        attachments.filter { $0.questionID == activeQuestionID }
    }

    private var canAttachMoreImages: Bool {
        currentAttachments.count < quickAddMaxImages
    }

    private var photoPickerMaxSelection: Int {
        max(1, quickAddMaxImages - currentAttachments.count)
    }

    private var isProcessingCurrentImages: Bool {
        currentAttachments.contains { $0.status == .recognizing }
    }

    private var isProcessingRoundImages: Bool {
        guard inClarify, !roundQuestions.isEmpty else { return isProcessingCurrentImages }
        let ids = Set(roundQuestions.map(\.id))
        return attachments.contains { attachment in
            guard let qid = attachment.questionID, ids.contains(qid) else { return false }
            return attachment.status == .recognizing
        }
    }

    private var hasNormalSendableContent: Bool {
        !trimmedText.isEmpty || !ocrTexts(for: nil).isEmpty
    }

    private var normalSubmitDisabled: Bool {
        isSubmitting || isProcessingCurrentImages || !hasNormalSendableContent
    }

    var body: some View {
        ZStack {
            Color("LaunchBackground")
                .ignoresSafeArea()

            Circle()
                .fill(quickAddAccent.opacity(0.12))
                .frame(width: 340, height: 340)
                .blur(radius: 24)
                .offset(x: 150, y: -260)
                .allowsHitTesting(false)

            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 22)
                    .padding(.top, 10)
                    .padding(.bottom, 4)

                GeometryReader { geo in
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 0) {
                                if inClarify {
                                    plannerContent
                                } else if conversation.isEmpty {
                                    emptyStateContent
                                } else {
                                    conversationContent
                                }

                                Color.clear
                                    .frame(height: 1)
                                    .id("quickadd-bottom")
                            }
                            .padding(.horizontal, 22)
                            .padding(.top, 6)
                            .padding(.bottom, 14)
                            .frame(minHeight: geo.size.height, alignment: .top)
                        }
                        .scrollDismissesKeyboard(.never)
                        .onChange(of: conversation.count) { _, _ in
                            if !inClarify {
                                scrollToBottom(proxy)
                            }
                        }
                        .onChange(of: clarifyRound) { _, newRound in
                            if newRound > 0 {
                                scrollToPlannerTop(proxy)
                            }
                        }
                        .onChange(of: currentQuestionIndex) { _, _ in
                            if inClarify {
                                scrollToPlannerTop(proxy)
                            }
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if inClarify {
                plannerComposer
            }
        }
        .onAppear { autoFocus() }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                refocusInput()
            }
        }
        .onChange(of: photoPickerItems) { _, items in
            handlePhotoPickerItems(items)
        }
        .onChange(of: showPhotoPicker) { _, isPresented in
            if !isPresented && !showCameraPicker && !isSubmitting {
                refocusInput()
            }
        }
        .photosPicker(
            isPresented: $showPhotoPicker,
            selection: $photoPickerItems,
            maxSelectionCount: photoPickerMaxSelection,
            matching: .images
        )
        .fullScreenCover(isPresented: $showCameraPicker, onDismiss: {
            if !isSubmitting {
                refocusInput()
            }
        }) {
            QuickAddCameraPicker(
                onPicked: { image in
                    showCameraPicker = false
                    addImage(image, questionID: activeQuestionID)
                },
                onCancel: {
                    showCameraPicker = false
                }
            )
            .ignoresSafeArea()
        }
        .sheet(item: $editingAttachmentTarget) { target in
            QuickAddOCRTextEditor(
                initialText: attachments.first(where: { $0.id == target.id })?.text ?? ""
            ) { newText in
                updateAttachmentText(id: target.id, text: newText)
            }
        }
    }

    // MARK: - 首次输入界面

    @ViewBuilder
    private var emptyStateContent: some View {
        Spacer().frame(height: 30)

        Text("快速记一条")
            .font(.system(size: 32, weight: .heavy, design: .rounded))
            .foregroundStyle(.primary)
        Text("说一句，或拍张图识别文字，AI 自动拆出时间和提醒。")
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.top, 8)

        inputCard
            .padding(.top, 26)

        errorView
            .padding(.top, 14)

        submitButton
            .padding(.top, 20)

        Spacer(minLength: 0)

        Text(isSubmitting ? "正在创建任务，请不要关闭" : "按键盘上的发送键也能直接添加")
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 8)
    }

    // MARK: - 普通对话 / 回答界面

    @ViewBuilder
    private var conversationContent: some View {
        conversationPanel
            .padding(.top, 10)

        inputCard
            .padding(.top, 12)

        errorView
            .padding(.top, 12)

        submitButton
            .padding(.top, 12)
    }

    private var conversationPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(conversation) { message in
                HStack(alignment: .top, spacing: 0) {
                    if message.role == "user" {
                        Spacer(minLength: 28)
                    }
                    messageBubble(message)
                    if message.role != "user" {
                        Spacer(minLength: 28)
                    }
                }
            }
        }
    }

    private func messageBubble(_ message: QuickAddMessage) -> some View {
        HStack(alignment: .top, spacing: 7) {
            if message.role != "user" {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(quickAddAccent)
                    .padding(.top, 3)
            }
            Text(message.display)
                .font(.system(size: 15, weight: message.role == "user" ? .semibold : .medium))
                .foregroundStyle(message.role == "user" ? Color.white : Color.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .background(
                    message.role == "user" ? quickAddAccent : Color(uiColor: .secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
        }
    }

    // MARK: - Planner 式追问界面

    @ViewBuilder
    private var plannerContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !originalRequest.isEmpty {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "text.quote")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                    Text(originalRequest)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            pagerRow

            if let question = currentQuestion {
                questionCard(question)
                optionsSection(question)
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 10)
        .id("planner-top")
    }

    private var pagerRow: some View {
        HStack(spacing: 10) {
            if roundQuestions.count > 1 {
                pagerButton(systemName: "chevron.left", label: "上一题", disabled: currentQuestionIndex == 0 || isSubmitting) {
                    goToQuestion(currentQuestionIndex - 1)
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text("AI 追问")
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundStyle(quickAddAccent)
                    if clarifyRound > 0 {
                        Text("第 \(clarifyRound) 轮")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(quickAddAccent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(quickAddAccent.opacity(0.12), in: Capsule())
                    }
                    Spacer(minLength: 0)
                    Text("\(currentQuestionIndex + 1) / \(roundQuestions.count)")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 5) {
                    ForEach(roundQuestions.indices, id: \.self) { index in
                        let isCurrent = index == currentQuestionIndex
                        let answered = !answerValue(for: roundQuestions[index]).isEmpty
                        Capsule()
                            .fill(isCurrent ? quickAddAccent : (answered ? quickAddAccent.opacity(0.4) : Color.primary.opacity(0.12)))
                            .frame(width: isCurrent ? 22 : 8, height: 4)
                            .animation(.easeOut(duration: 0.16), value: currentQuestionIndex)
                    }
                }
            }

            if roundQuestions.count > 1 {
                pagerButton(systemName: "chevron.right", label: "下一题", disabled: currentQuestionIndex >= roundQuestions.count - 1 || isSubmitting) {
                    goToQuestion(currentQuestionIndex + 1)
                }
            }
        }
    }

    private func pagerButton(systemName: String, label: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 14.5, weight: .bold))
                .foregroundStyle(disabled ? Color.secondary.opacity(0.35) : quickAddAccent)
                .frame(width: 40, height: 40)
                .background(
                    Circle()
                        .fill(disabled ? Color.primary.opacity(0.05) : quickAddAccent.opacity(0.12))
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(label)
    }

    private func questionCard(_ question: QuickAddQuestion) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(question.question)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Text(question.options.isEmpty ? "直接在下方输入框回答" : "点一个选项，或在下方输入框自由回答")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground))
        )
    }

    @ViewBuilder
    private func optionsSection(_ question: QuickAddQuestion) -> some View {
        if !question.options.isEmpty {
            VStack(spacing: 8) {
                ForEach(question.options.indices, id: \.self) { index in
                    let option = question.options[index]
                    let selected = selectedOptions[question.id] == option
                    Button {
                        chooseOption(option, for: question)
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 16, weight: .semibold))
                                .padding(.top, 1)
                            Text(option.label)
                                .font(.system(size: 15, weight: .semibold))
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(selected ? quickAddAccent : Color.primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .fill(selected ? quickAddAccent.opacity(0.14) : Color(uiColor: .secondarySystemBackground))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .strokeBorder(
                                    selected ? quickAddAccent.opacity(0.55) : Color.primary.opacity(0.08),
                                    lineWidth: selected ? 1.5 : 1
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isSubmitting)
                    .opacity(isSubmitting ? 0.6 : 1)
                }
            }
        }
    }

    private var plannerComposer: some View {
        VStack(spacing: 10) {
            inputCard
            errorView
            plannerPrimaryButton
        }
        .padding(.horizontal, 22)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Divider().opacity(0.35)
        }
    }

    private var plannerPrimaryButton: some View {
        Button {
            performPlannerPrimaryAction()
        } label: {
            HStack(spacing: 8) {
                if isSubmitting {
                    ProgressView()
                        .tint(.white)
                    Text("AI 正在理解…")
                } else if allQuestionsAnswered {
                    Image(systemName: "checkmark")
                    Text("提交回答")
                } else if hasNextQuestion {
                    Image(systemName: "chevron.right")
                    Text("下一题")
                } else {
                    Image(systemName: "arrow.up")
                    Text("提交回答")
                }
            }
            .font(.system(size: 17, weight: .bold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(quickAddAccent)
        .disabled(primaryDisabled)
        .opacity(primaryDisabled ? 0.55 : 1)
    }

    // MARK: - 通用组件

    private var topBar: some View {
        HStack {
            HStack(spacing: 7) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(quickAddAccent)
                Text("任务")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())

            Spacer()

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 38, height: 38)
                    .background(.regularMaterial, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")
        }
    }

    private var inputBinding: Binding<String> {
        if inClarify, let question = currentQuestion {
            return Binding(
                get: { freeAnswers[question.id] ?? "" },
                set: { newValue in
                    let clipped = String(newValue.prefix(140))
                    freeAnswers[question.id] = clipped
                    if !clipped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        selectedOptions[question.id] = nil
                    }
                    if errorMessage != nil {
                        errorMessage = nil
                    }
                }
            )
        }
        return Binding(
            get: { text },
            set: { newValue in
                text = String(newValue.prefix(800))
                if errorMessage != nil {
                    errorMessage = nil
                }
            }
        )
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: inClarify ? 8 : 10) {
            HStack(alignment: inClarify ? .center : .top, spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(quickAddAccent)
                    .padding(.top, inClarify ? 0 : 4)

                TextField(inputPlaceholder, text: inputBinding)
                    .font(.system(size: inClarify ? 16.5 : 18, weight: .semibold))
                    .foregroundStyle(.primary)
                    .focused($inputFocused)
                    .submitLabel(inputSubmitLabel)
                    .onSubmit {
                        if inClarify {
                            handlePlannerKeyboardSubmit()
                        } else {
                            submitTyped()
                        }
                    }
                    .disabled(isSubmitting)
                    .accessibilityLabel(inClarify ? "回答当前问题" : "任务内容")

                if inClarify {
                    HStack(spacing: 6) {
                        photoPickerButton(compact: true)
                        cameraButton(compact: true)
                    }
                }
            }

            if !currentAttachments.isEmpty {
                attachmentStrip
            }

            if !inClarify {
                HStack(spacing: 8) {
                    photoPickerButton(compact: false)
                    cameraButton(compact: false)
                    Spacer(minLength: 0)
                    if !currentAttachments.isEmpty {
                        Text("\(currentAttachments.count)/\(quickAddMaxImages) 张")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, inClarify ? 11 : 14)
        .frame(minHeight: inClarify ? 54 : 76, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(
                    inputFocused ? quickAddAccent.opacity(0.65) : Color.primary.opacity(0.06),
                    lineWidth: 1.5
                )
        )
    }

    private func photoPickerButton(compact: Bool) -> some View {
        Button {
            guard canAttachMoreImages else {
                errorMessage = "每条消息最多添加 \(quickAddMaxImages) 张图片"
                return
            }
            errorMessage = nil
            inputFocused = false
            showPhotoPicker = true
        } label: {
            attachmentActionLabel(systemName: "photo.on.rectangle", title: "图片", compact: compact)
        }
        .buttonStyle(.plain)
        .disabled(isSubmitting || !canAttachMoreImages)
        .opacity((isSubmitting || !canAttachMoreImages) ? 0.4 : 1)
        .accessibilityLabel("从相册添加图片")
    }

    private func cameraButton(compact: Bool) -> some View {
        Button {
            openCamera()
        } label: {
            attachmentActionLabel(systemName: "camera.fill", title: "拍照", compact: compact)
        }
        .buttonStyle(.plain)
        .disabled(isSubmitting || !canAttachMoreImages)
        .opacity((isSubmitting || !canAttachMoreImages) ? 0.4 : 1)
        .accessibilityLabel("拍照并识别文字")
    }

    @ViewBuilder
    private func attachmentActionLabel(systemName: String, title: String, compact: Bool) -> some View {
        if compact {
            Image(systemName: systemName)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(quickAddAccent)
                .frame(width: 34, height: 34)
                .background(quickAddAccent.opacity(0.12), in: Circle())
        } else {
            HStack(spacing: 5) {
                Image(systemName: systemName)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(quickAddAccent)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(quickAddAccent.opacity(0.12), in: Capsule())
        }
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(currentAttachments.enumerated()), id: \.element.id) { index, attachment in
                    attachmentChip(attachment, index: index + 1)
                }
            }
            .padding(.vertical, 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func attachmentChip(_ attachment: QuickAddImageAttachment, index: Int) -> some View {
        HStack(spacing: 7) {
            Button {
                guard attachment.status == .done else { return }
                editingAttachmentTarget = QuickAddAttachmentEditorTarget(id: attachment.id)
            } label: {
                HStack(spacing: 7) {
                    Image(uiImage: attachment.thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 42, height: 42)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        attachmentStatusTitle(attachment, index: index)
                        attachmentStatusSubtitle(attachment)
                    }
                    .frame(width: 126, alignment: .leading)
                }
            }
            .buttonStyle(.plain)
            .disabled(attachment.status != .done || isSubmitting)
            .accessibilityLabel(attachmentAccessibilityLabel(attachment, index: index))

            Button {
                removeAttachment(attachment.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.secondary.opacity(0.75))
            }
            .buttonStyle(.plain)
            .disabled(isSubmitting)
            .accessibilityLabel("移除图片 \(index)")
        }
        .padding(6)
        .background(
            Color(uiColor: .systemBackground).opacity(0.9),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func attachmentStatusTitle(_ attachment: QuickAddImageAttachment, index: Int) -> some View {
        switch attachment.status {
        case .recognizing:
            HStack(spacing: 5) {
                ProgressView()
                    .controlSize(.mini)
                Text("图片 \(index) 识别中…")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        case .done:
            Text("图片 \(index) · 已识别 \(attachment.text.count) 字")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(quickAddAccent)
        case .failed(_):
            Text("图片 \(index) 未识别到文字")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.red)
        }
    }

    @ViewBuilder
    private func attachmentStatusSubtitle(_ attachment: QuickAddImageAttachment) -> some View {
        switch attachment.status {
        case .recognizing:
            Text("请稍等，正在提取图片里的文字")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case .done:
            Text(attachment.text.replacingOccurrences(of: "\n", with: " "))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case .failed(let message):
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.red.opacity(0.85))
                .lineLimit(2)
        }
    }

    private func attachmentAccessibilityLabel(_ attachment: QuickAddImageAttachment, index: Int) -> String {
        switch attachment.status {
        case .recognizing:
            return "图片 \(index)，正在识别文字"
        case .done:
            return "图片 \(index)，已识别 \(attachment.text.count) 字，点按可编辑"
        case .failed(let message):
            return "图片 \(index)，识别失败：\(message)"
        }
    }

    @ViewBuilder
    private var errorView: some View {
        if let errorMessage {
            Label {
                Text(errorMessage)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.circle.fill")
            }
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(.red)
            .transition(.opacity)
        }
    }

    private var submitButton: some View {
        Button {
            submitTyped()
        } label: {
            HStack(spacing: 8) {
                if isSubmitting {
                    ProgressView()
                        .tint(.white)
                    Text("AI 正在识别…")
                } else {
                    Image(systemName: "arrow.up")
                    Text("添加任务")
                }
            }
            .font(.system(size: 17, weight: .bold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(quickAddAccent)
        .disabled(normalSubmitDisabled)
        .opacity(normalSubmitDisabled ? 0.55 : 1)
    }

    // MARK: - 交互

    private func autoFocus() {
        DispatchQueue.main.async {
            inputFocused = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                if !isSubmitting {
                    inputFocused = true
                }
            }
        }
    }

    private func refocusInput() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            if !isSubmitting {
                inputFocused = true
            }
        }
    }

    // MARK: - 图片与拍照 OCR

    private func openCamera() {
        guard !isSubmitting, canAttachMoreImages else { return }
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            errorMessage = "当前设备不能使用相机"
            return
        }
        errorMessage = nil
        inputFocused = false
        showCameraPicker = true
    }

    private func handlePhotoPickerItems(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        let targetQuestionID = activeQuestionID
        let existingCount = attachments.filter { $0.questionID == targetQuestionID }.count
        let available = max(0, quickAddMaxImages - existingCount)
        photoPickerItems = []
        guard available > 0 else {
            errorMessage = "每条消息最多添加 \(quickAddMaxImages) 张图片"
            return
        }
        let selected = Array(items.prefix(available))
        if !selected.isEmpty {
            errorMessage = nil
            inputFocused = false
        }
        for item in selected {
            loadPhotoPickerItem(item, questionID: targetQuestionID)
        }
    }

    private func loadPhotoPickerItem(_ item: PhotosPickerItem, questionID: UUID?) {
        Task { @MainActor in
            do {
                guard let data = try await item.loadTransferable(type: Data.self),
                      let image = UIImage(data: data) else {
                    errorMessage = "这张图片读取失败，换一张试试。"
                    return
                }
                addImage(image, questionID: questionID)
            } catch {
                errorMessage = "这张图片读取失败，换一张试试。"
            }
        }
    }

    private func addImage(_ image: UIImage, questionID: UUID?) {
        let existingCount = attachments.filter { $0.questionID == questionID }.count
        guard existingCount < quickAddMaxImages else {
            errorMessage = "每条消息最多添加 \(quickAddMaxImages) 张图片"
            return
        }
        let attachmentID = UUID()
        let thumbnail = image.preparingThumbnail(of: CGSize(width: 96, height: 96)) ?? image
        attachments.append(
            QuickAddImageAttachment(
                id: attachmentID,
                questionID: questionID,
                thumbnail: thumbnail,
                status: .recognizing,
                text: ""
            )
        )
        errorMessage = nil

        DispatchQueue.global(qos: .userInitiated).async {
            let result = QuickAddOCR.recognize(image)
            DispatchQueue.main.async {
                guard let index = attachments.firstIndex(where: { $0.id == attachmentID }) else { return }
                switch result {
                case .success(let text):
                    attachments[index].status = .done
                    attachments[index].text = text
                case .failure(let message):
                    attachments[index].status = .failed(message)
                    attachments[index].text = ""
                }
            }
        }
    }

    private func removeAttachment(_ id: UUID) {
        guard !isSubmitting else { return }
        attachments.removeAll { $0.id == id }
        if editingAttachmentTarget?.id == id {
            editingAttachmentTarget = nil
        }
    }

    private func updateAttachmentText(id: UUID, text: String) {
        guard let index = attachments.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        attachments[index].text = trimmed
        attachments[index].status = trimmed.isEmpty ? .failed("图片没有识别文字") : .done
    }

    private func ocrTexts(for questionID: UUID?) -> [String] {
        attachments
            .filter { $0.questionID == questionID && $0.status == .done }
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func ocrPromptBlock(for questionID: UUID?) -> String {
        let texts = ocrTexts(for: questionID)
        guard !texts.isEmpty else { return "" }
        if texts.count == 1 {
            return "【图片识别文字】\n\(texts[0])"
        }
        return texts.enumerated().map { index, text in
            "【图片\(index + 1) 识别文字】\n\(text)"
        }.joined(separator: "\n\n")
    }

    private func clearSentAttachments(fromClarify: Bool, roundQuestionIDs: Set<UUID>) {
        if fromClarify {
            attachments.removeAll { attachment in
                guard let qid = attachment.questionID else { return false }
                return roundQuestionIDs.contains(qid)
            }
        } else {
            attachments.removeAll { $0.questionID == nil }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo("quickadd-bottom", anchor: .bottom)
            }
        }
    }

    private func scrollToPlannerTop(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            withAnimation(.easeOut(duration: 0.16)) {
                proxy.scrollTo("planner-top", anchor: .top)
            }
        }
    }

    private func answerValue(for question: QuickAddQuestion) -> String {
        let base: String
        if let option = selectedOptions[question.id] {
            base = option.value.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            base = (freeAnswers[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let ocr = ocrTexts(for: question.id).joined(separator: "\n")
        return [base, ocr].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func answerDisplay(for question: QuickAddQuestion) -> String {
        let base: String
        if let option = selectedOptions[question.id] {
            base = option.label.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            base = (freeAnswers[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let hasImages = !ocrTexts(for: question.id).isEmpty
        if base.isEmpty && hasImages {
            return "图片识别文字"
        }
        return hasImages ? base + "（含图片文字）" : base
    }

    private func goToQuestion(_ index: Int) {
        guard !isSubmitting, roundQuestions.indices.contains(index) else { return }
        errorMessage = nil
        withAnimation(.easeOut(duration: 0.16)) {
            currentQuestionIndex = index
        }
    }

    private func chooseOption(_ option: QuickAddOption, for question: QuickAddQuestion) {
        guard !isSubmitting else { return }
        errorMessage = nil
        selectedOptions[question.id] = option
        freeAnswers[question.id] = ""
        if currentQuestionIndex < roundQuestions.count - 1 {
            withAnimation(.easeOut(duration: 0.16)) {
                currentQuestionIndex += 1
            }
        } else {
            refocusInput()
        }
    }

    private func performPlannerPrimaryAction() {
        guard !isSubmitting else { return }
        if allQuestionsAnswered {
            submitAllAnswers()
            return
        }
        guard let question = currentQuestion, !answerValue(for: question).isEmpty else { return }
        if hasNextQuestion {
            goToQuestion(currentQuestionIndex + 1)
        } else {
            submitAllAnswers()
        }
    }

    private func handlePlannerKeyboardSubmit() {
        guard !isSubmitting else { return }
        if currentQuestionIndex < roundQuestions.count - 1 && !currentAnswerIsEmpty {
            goToQuestion(currentQuestionIndex + 1)
            return
        }
        if allQuestionsAnswered || (currentQuestionIndex == roundQuestions.count - 1 && !currentAnswerIsEmpty) {
            submitAllAnswers()
        }
    }

    private func submitAllAnswers() {
        guard !isSubmitting, !roundQuestions.isEmpty else { return }
        guard !isProcessingRoundImages else {
            errorMessage = "图片还在识别文字，稍等一下"
            return
        }
        var entries: [(question: String, answer: String)] = []
        var displayLines: [String] = []
        for (index, question) in roundQuestions.enumerated() {
            let value = answerValue(for: question)
            if value.isEmpty {
                goToQuestion(index)
                errorMessage = "第 \(index + 1) 题还没有回答"
                refocusInput()
                return
            }
            entries.append((question.question, value))
            displayLines.append("\(index + 1). \(answerDisplay(for: question))")
        }
        let composed = composePlannerAnswers(entries)
        let display = "第 \(clarifyRound) 轮回答：\n" + displayLines.joined(separator: "\n")
        sendRequest(content: composed, display: display, fromClarify: true)
    }

    private func composePlannerAnswers(_ entries: [(question: String, answer: String)]) -> String {
        let header = "针对这轮追问的回答："
        let questionLines = entries.enumerated().map {
            "问题 \($0.offset + 1)：\(String($0.element.question.prefix(48)))"
        }
        let fixedLength = header.count
            + questionLines.reduce(0) { $0 + $1.count }
            + entries.count * 12
        let answerBudget = max(60, (quickAddMaxPayloadLength - fixedLength) / max(1, entries.count))
        var lines: [String] = [header]
        for (index, entry) in entries.enumerated() {
            lines.append(questionLines[index])
            lines.append("回答 \(index + 1)：\(String(entry.answer.prefix(answerBudget)))")
        }
        return String(lines.joined(separator: "\n").prefix(quickAddMaxPayloadLength))
    }

    private func submitTyped() {
        guard !isSubmitting else { return }
        guard !isProcessingCurrentImages else {
            errorMessage = "图片还在识别文字，稍等一下"
            return
        }
        let typed = trimmedText
        let ocrBlock = ocrPromptBlock(for: nil)
        guard !typed.isEmpty || !ocrBlock.isEmpty else { return }
        let combined = [typed, ocrBlock].filter { !$0.isEmpty }.joined(separator: "\n\n")
        let content = String(combined.prefix(quickAddMaxPayloadLength))
        let display: String
        if typed.isEmpty {
            let ocrOnly = ocrTexts(for: nil).joined(separator: " ")
            display = "图片文字：" + String(ocrOnly.prefix(160))
        } else if ocrBlock.isEmpty {
            display = typed
        } else {
            display = typed + "\n（附图片识别文字）"
        }
        sendRequest(content: content, display: display, fromClarify: false)
    }

    private func buildQuestions(from result: QuickAddResponse) -> [QuickAddQuestion] {
        var questions: [QuickAddQuestion] = []
        for dto in result.questions ?? [] {
            let q = dto.question.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { continue }
            questions.append(QuickAddQuestion(question: q, options: dto.options ?? []))
        }
        if questions.isEmpty {
            let single = (result.question ?? result.reply ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !single.isEmpty {
                questions.append(QuickAddQuestion(question: single, options: result.options ?? []))
            }
        }
        return questions
    }

    private func historyDescription(for questions: [QuickAddQuestion]) -> String {
        questions.enumerated().map { index, question in
            var line = "追问 \(index + 1)：\(question.question)"
            if !question.options.isEmpty {
                line += "\n选项：" + question.options.map(\.label).joined(separator: " / ")
            }
            return line
        }.joined(separator: "\n")
    }

    @MainActor
    private func sendRequest(content: String, display: String, fromClarify: Bool) {
        guard !isSubmitting else { return }
        let contentToSend = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !contentToSend.isEmpty else { return }

        let requestHistory = history
        let requestClarifyRound = fromClarify ? clarifyRound : 0
        let requestRoundQuestionIDs = fromClarify ? Set(roundQuestions.map(\.id)) : []
        let previousText = text
        let userMessage = QuickAddMessage(
            role: "user",
            content: contentToSend,
            display: display.trimmingCharacters(in: .whitespacesAndNewlines)
        )

        if originalRequest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            originalRequest = display.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        isSubmitting = true
        errorMessage = nil
        withAnimation(.easeOut(duration: 0.18)) {
            conversation.append(userMessage)
        }
        if !fromClarify {
            text = ""
        }

        Task { @MainActor in
            do {
                let result = try await QuickAddService.ingest(
                    text: contentToSend,
                    history: requestHistory,
                    clarifyRound: requestClarifyRound
                )
                isSubmitting = false
                let reply = result.reply?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                if result.mode == "clarify" {
                    let questionList = buildQuestions(from: result)
                    if questionList.isEmpty {
                        throw QuickAddServiceError(message: "AI 没有给出明确的问题，请再试一次。")
                    }
                    let newRound = result.clarifyRound ?? (clarifyRound + 1)
                    history = requestHistory + [
                        QuickAddHistoryMessage(role: "user", content: contentToSend),
                        QuickAddHistoryMessage(role: "assistant", content: historyDescription(for: questionList)),
                    ]
                    withAnimation(.easeOut(duration: 0.18)) {
                        clarifyRound = newRound
                        roundQuestions = questionList
                        currentQuestionIndex = 0
                        freeAnswers = [:]
                        selectedOptions = [:]
                        clearSentAttachments(
                            fromClarify: fromClarify,
                            roundQuestionIDs: requestRoundQuestionIDs
                        )
                    }
                    errorMessage = nil
                    refocusInput()
                    return
                }

                let actions = result.actions ?? []
                if !actions.isEmpty {
                    clearSentAttachments(
                        fromClarify: fromClarify,
                        roundQuestionIDs: requestRoundQuestionIDs
                    )
                    let finalReply = reply.isEmpty ? "已添加" : reply
                    onSaved(finalReply)
                    dismiss()
                    return
                }

                if !reply.isEmpty {
                    history = requestHistory + [
                        QuickAddHistoryMessage(role: "user", content: contentToSend),
                        QuickAddHistoryMessage(role: "assistant", content: reply),
                    ]
                    withAnimation(.easeOut(duration: 0.18)) {
                        conversation.append(
                            QuickAddMessage(role: "assistant", content: reply, display: reply)
                        )
                        roundQuestions = []
                        currentQuestionIndex = 0
                        freeAnswers = [:]
                        selectedOptions = [:]
                        clarifyRound = 0
                        clearSentAttachments(
                            fromClarify: fromClarify,
                            roundQuestionIDs: requestRoundQuestionIDs
                        )
                    }
                    errorMessage = nil
                    refocusInput()
                } else {
                    if let index = conversation.lastIndex(where: { $0.id == userMessage.id }) {
                        conversation.remove(at: index)
                    }
                    if !fromClarify && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        text = previousText
                    }
                    errorMessage = "没识别出要添加的任务，换个说法再试试。"
                    refocusInput()
                }
            } catch {
                isSubmitting = false
                if let index = conversation.lastIndex(where: { $0.id == userMessage.id }) {
                    conversation.remove(at: index)
                }
                if !fromClarify && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    text = previousText
                }
                errorMessage = error.localizedDescription
                refocusInput()
            }
        }
    }
}

private struct QuickAddMessage: Identifiable {
    let id = UUID()
    let role: String
    let content: String
    let display: String
}

private enum QuickAddImageStatus: Equatable {
    case recognizing
    case done
    case failed(String)
}

private struct QuickAddImageAttachment: Identifiable {
    let id: UUID
    let questionID: UUID?
    let thumbnail: UIImage
    var status: QuickAddImageStatus
    var text: String
}

private struct QuickAddAttachmentEditorTarget: Identifiable {
    let id: UUID
}

private struct QuickAddOCRTextEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    let onSave: (String) -> Void

    init(initialText: String, onSave: @escaping (String) -> Void) {
        _text = State(initialValue: initialText)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .font(.system(size: 16))
                .padding(12)
                .background(Color(uiColor: .systemBackground))
                .navigationTitle("图片识别文字")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") {
                            dismiss()
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") {
                            onSave(text)
                            dismiss()
                        }
                        .fontWeight(.semibold)
                    }
                }
        }
    }
}

private struct QuickAddCameraPicker: UIViewControllerRepresentable {
    let onPicked: (UIImage) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.allowsEditing = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let parent: QuickAddCameraPicker

        init(_ parent: QuickAddCameraPicker) {
            self.parent = parent
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage {
                parent.onPicked(image)
            } else {
                parent.onCancel()
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.onCancel()
        }
    }
}

private enum QuickAddOCRResult {
    case success(String)
    case failure(String)
}

private enum QuickAddOCR {
    static func recognize(_ image: UIImage) -> QuickAddOCRResult {
        let normalized = normalizedImage(image, maxDimension: 2000)
        guard let cgImage = normalized.cgImage else {
            return .failure("图片读取失败，换一张试试")
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        do {
            try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
        } catch {
            return .failure("图片文字识别失败，换一张试试")
        }

        let observations = (request.results ?? []).sorted { lhs, rhs in
            let dy = lhs.boundingBox.midY - rhs.boundingBox.midY
            if abs(dy) > 0.012 {
                return dy > 0
            }
            return lhs.boundingBox.minX < rhs.boundingBox.minX
        }
        let lines = observations.compactMap { observation -> String? in
            let line = observation.topCandidates(1).first?.string
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return line.isEmpty ? nil : line
        }
        let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            return .failure("没识别到文字，换一张清晰的截图或照片试试")
        }
        return .success(text)
    }

    private static func normalizedImage(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        guard pixelWidth > 0, pixelHeight > 0 else { return image }
        let scale = min(1, maxDimension / max(pixelWidth, pixelHeight))
        let targetSize = CGSize(
            width: max(1, floor(pixelWidth * scale)),
            height: max(1, floor(pixelHeight * scale))
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            UIColor.white.setFill()
            UIRectFill(CGRect(origin: .zero, size: targetSize))
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
}

private struct QuickAddQuestion: Identifiable {
    let id: UUID
    let question: String
    let options: [QuickAddOption]

    init(question: String, options: [QuickAddOption]) {
        self.id = UUID()
        self.question = question
        self.options = options
    }
}

private struct QuickAddRequest: Encodable {
    let text: String
    let allowClarify: Bool
    let history: [QuickAddHistoryMessage]
    let clarifyRound: Int
}

private struct QuickAddHistoryMessage: Codable {
    let role: String
    let content: String
}

private struct QuickAddOption: Decodable, Equatable {
    let label: String
    let value: String
}

private struct QuickAddClarifyQuestionDTO: Decodable {
    let question: String
    let options: [QuickAddOption]?
}

private struct QuickAddResponse: Decodable {
    struct Action: Decodable {
        let type: String
        let title: String?
    }

    let ok: Bool?
    let mode: String?
    let reply: String?
    let question: String?
    let options: [QuickAddOption]?
    let questions: [QuickAddClarifyQuestionDTO]?
    let clarifyRound: Int?
    let allowFreeText: Bool?
    let error: String?
    let actions: [Action]?
}

private struct QuickAddServiceError: LocalizedError {
    let message: String

    var errorDescription: String? { message }
}

private enum QuickAddService {
    static func ingest(
        text: String,
        history: [QuickAddHistoryMessage],
        clarifyRound: Int
    ) async throws -> QuickAddResponse {
        guard let url = URL(string: quickAddBaseURL + "/api/ai/ingest") else {
            throw QuickAddServiceError(message: "服务地址无效")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(
            QuickAddRequest(
                text: text,
                allowClarify: true,
                history: history,
                clarifyRound: clarifyRound
            )
        )

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost:
                throw QuickAddServiceError(message: "没有联网，连上网络再试一次。")
            case .timedOut:
                throw QuickAddServiceError(message: "AI 响应有点慢，稍后再试一次。")
            default:
                throw QuickAddServiceError(message: "暂时连不上任务服务，检查网络后再试。")
            }
        } catch {
            throw QuickAddServiceError(message: "发送失败，稍后再试一次。")
        }

        let parsed = try? JSONDecoder().decode(QuickAddResponse.self, from: data)
        guard let http = response as? HTTPURLResponse else {
            throw QuickAddServiceError(message: "服务器没有正常响应，稍后再试。")
        }
        if (200..<300).contains(http.statusCode), parsed?.ok != false {
            return parsed ?? QuickAddResponse(
                ok: true,
                mode: nil,
                reply: nil,
                question: nil,
                options: nil,
                questions: nil,
                clarifyRound: nil,
                allowFreeText: nil,
                error: nil,
                actions: []
            )
        }
        if let message = parsed?.error, !message.isEmpty {
            throw QuickAddServiceError(message: message)
        }
        if let message = parsed?.reply, !message.isEmpty {
            throw QuickAddServiceError(message: message)
        }
        throw QuickAddServiceError(message: "AI 暂时没有响应，稍后再试一次。")
    }
}