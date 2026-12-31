import SwiftUI

/// Shared by the Fetch Lyrics sheet and the settings popover
struct LyricsSourceToggles: View {
    @Binding var sources: LyricsSources

    var body: some View {
        Toggle(isOn: $sources.useLRCLIB) { Text(verbatim: "LRCLIB") }.toggleStyle(.checkbox)
        Toggle(isOn: $sources.useKaralyr) { Text(verbatim: "Karalyr") }.toggleStyle(.checkbox)
        Toggle(isOn: $sources.useLyricsOvh) { Text(verbatim: "Lyrics.ovh") }.toggleStyle(.checkbox)
    }
}

struct LyricsEndpointField: View {
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Custom lyrics server (LRCLIB-compatible)", comment: "Label of the address field of a lyrics server")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("", text: $text, prompt: Text(verbatim: "https://lyrics.example.com"))
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
            if LyricsSources(customURL: text).isCustomURLInvalid {
                Text("Enter an address that starts with http:// or https://", comment: "Error under the address field of a lyrics server")
                    .font(.system(size: 10.5))
                    .foregroundStyle(TC.danger)
            } else {
                Text("Asked first when set", comment: "Hint under the address field of a lyrics server")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
