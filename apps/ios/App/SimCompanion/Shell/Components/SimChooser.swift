// The SIM chooser of the keypad and the composer (D17-UI-PLAN.md section 8): shown only when the Android phone
// reports more than one SIM. "Default SIM" (nil) leaves the choice to the Android phone's own default; a SIM's label
// or carrier is shown as written, else "SIM n". The defaults themselves are set on the Android phone.

import SimCompanionProtocol
import SimCompanionShell
import SwiftUI

struct ShellSimChooser: View {
    let sims: [SCv1_SimStatus]
    @Binding var selection: Data?

    var body: some View {
        if sims.count > 1 {
            Picker(selection: $selection) {
                Text(shell: .simChooserDefault)
                    .tag(Data?.none)
                ForEach(Array(sims.enumerated()), id: \.offset) { index, sim in
                    Text(verbatim: ShellFormat.sim(SimCard(sim, index: index).name))
                        .tag(Data?.some(sim.simRef))
                }
            } label: {
                Label {
                    Text(shell: .simChooser)
                } icon: {
                    Image(systemName: "simcard")
                }
            }
            .pickerStyle(.menu)
            .tint(ShellTheme.accent)
        }
    }
}
