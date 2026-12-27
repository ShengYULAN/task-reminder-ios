import SwiftUI
import Foundation

private let quickAddBaseURL = "https://tasks.suixietai.dpdns.org"
private let quickAddAccent = Color(red: 0.29, green: 0.44, blue: 1.0)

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
        isSubmitting || (!allQuestionsAnswered && currentAnswerIsEmpty)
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
    }

    // MARK: - 首次输入界面

    @ViewBuilder
    private var emptyStateContent: some View {
        Spacer().frame(height: 30)

        Text("快速记一条")
            .font(.system(size: 32, weight: .heavy, design: .rounded))
            .foregroundStyle(.primary)
        Text("说一句就行，AI 自动拆出时间和提醒。")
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
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(quickAddAccent)
                .padding(.top, 4)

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
        }
        .padding(.horizontal, 16)
        .padding(.vertical, inClarify ? 13 : 18)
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
        .disabled(trimmedText.isEmpty || isSubmitting)
        .opacity(trimmedText.isEmpty ? 0.55 : 1)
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
        if let option = selectedOptions[question.id] {
            return option.value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (freeAnswers[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func answerDisplay(for question: QuickAddQuestion) -> String {
        if let option = selectedOptions[question.id] {
            return option.label.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (freeAnswers[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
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
        var lines: [String] = ["针对这轮追问的回答："]
        var displayLines: [String] = []
        for (index, question) in roundQuestions.enumerated() {
            let value = answerValue(for: question)
            if value.isEmpty {
                goToQuestion(index)
                errorMessage = "第 \(index + 1) 题还没有回答"
                refocusInput()
                return
            }
            let questionShort = String(question.question.prefix(60))
            let valueShort = String(value.prefix(160))
            let display = answerDisplay(for: question)
            lines.append("问题 \(index + 1)：\(questionShort)")
            lines.append("回答 \(index + 1)：\(valueShort)")
            displayLines.append("\(index + 1). \(display)")
        }
        let composed = lines.joined(separator: "\n")
        let display = "第 \(clarifyRound) 轮回答：\n" + displayLines.joined(separator: "\n")
        sendRequest(content: composed, display: display, fromClarify: true)
    }

    private func submitTyped() {
        guard !isSubmitting else { return }
        let content = trimmedText
        guard !content.isEmpty else { return }
        sendRequest(content: content, display: content, fromClarify: false)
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
                    let questions = buildQuestions(from: result)
                    if questions.isEmpty {
                        throw QuickAddServiceError(message: "AI 没有给出明确的问题，请再试一次。")
                    }
                    let newRound = result.clarifyRound ?? (clarifyRound + 1)
                    history = requestHistory + [
                        QuickAddHistoryMessage(role: "user", content: contentToSend),
                        QuickAddHistoryMessage(role: "assistant", content: historyDescription(for: questions)),
                    ]
                    withAnimation(.easeOut(duration: 0.18)) {
                        clarifyRound = newRound
                        roundQuestions = questions
                        currentQuestionIndex = 0
                        freeAnswers = [:]
                        selectedOptions = [:]
                    }
                    errorMessage = nil
                    refocusInput()
                    return
                }

                let actions = result.actions ?? []
                if !actions.isEmpty {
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
                    }
                    errorMessage = nil
                    refocusInput()
                } else {
                    if let index = conversation.lastIndex(where: { $0.id == userMessage.id }) {
                        conversation.remove(at: index)
                    }
                    if !fromClarify && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        text = contentToSend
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
                    text = contentToSend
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