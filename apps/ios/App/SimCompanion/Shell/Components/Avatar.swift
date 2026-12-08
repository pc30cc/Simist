// A contact's monogram (owner decision D36: as the iPhone's Contacts app draws one): the initials as written (never
// upper-cased: Turkish dotted and dotless i) in white on the system grey with the system's soft gradient, in both
// appearances; a person symbol when there are no initials (a number alone). No photos. Hidden from VoiceOver: the name
// is next to it. Before D36 the circle took one of the eight icon-tile colours.

import SimCompanionShell
import SwiftUI

struct ShellAvatar: View {
    let initials: String
    var large = false
    @ScaledMetric(relativeTo: .body) private var rowSize = 40.0
    @ScaledMetric(relativeTo: .largeTitle) private var largeSize = 96.0

    var body: some View {
        let size = CGFloat(large ? largeSize : rowSize)
        ZStack {
            Circle().fill(ShellTheme.monogram.gradient)
            if initials.isEmpty {
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.5, weight: .medium))
            } else {
                Text(verbatim: initials)
                    .font(.shell(fixedSize: size * 0.42, weight: .medium,
                                 otherwise: .system(size: size * 0.42, weight: .medium, design: .rounded)))
                    .minimumScaleFactor(0.5)
            }
        }
        .foregroundStyle(ShellTheme.glyphOnColour)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
