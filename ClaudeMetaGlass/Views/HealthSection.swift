import CMGCore
import SwiftUI

/// Settings, "Health": asks for the values of the Health app and shows which ones came (ADR 0072).
struct HealthSection: View {
    let health: PhoneHealth
    @State private var isAsked: Bool?
    @State private var result: String?
    @State private var isReading = false

    var body: some View {
        Section {
            Text(isAsked == false ? "Missing: this app has not asked for Health yet." : isAsked == nil ? "Checking Health..." : "Ready")
            Button("Read Health now", action: read)
                .disabled(isReading)
            if isReading {
                ProgressView("Reading…")
            }
            if let result {
                Text(result)
            }
        } header: {
            Text("Health")
        } footer: {
            Text("""
            For questions such as "how many steps today" and "how did I sleep". The app keeps the last two weeks on this phone, because \
            iOS closes Health while the phone is locked. They go to your gateway only when you ask such a question. The charge of the \
            battery goes along with every question.
            """)
        }
        .task {
            await health.refresh()
            isAsked = health.report().ready
        }
    }

    private func read() {
        isReading = true
        result = nil
        Task {
            defer { isReading = false }
            // iOS shows its sheet only when there is something that it has not asked yet.
            let failure = await health.askPermission()
            isAsked = health.report().ready
            if let failure {
                result = failure
                return
            }
            let read = await health.read(within: .seconds(10))
            guard let values = read.values else {
                result = "Nothing was read (\(read.error?.rawValue ?? "failed")). \(read.detail ?? "")"
                return
            }
            let found = values.found
            result = """
            \((read.ageSeconds ?? 0) > 10 ? "Showing saved values. " : "")\
            Found: \(found.yes.isEmpty ? "nothing" : found.yes.joined(separator: ", ")).
            Not found: \(found.no.isEmpty ? "nothing" : found.no.joined(separator: ", ")).
            \(found.no.isEmpty ? "" : "Is one of them in the Health app? Then allow it there: your picture, Apps, this app.")
            \(values.trouble ?? read.detail ?? "")
            """
        }
    }
}
