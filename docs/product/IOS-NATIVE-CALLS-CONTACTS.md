# iPhone shell: calls and contacts as the iPhone's own apps, light and dark (D36)

Status: **IMPLEMENTED on branch `claude/d36-2tell-native`; compiled by CI only, not seen on a phone.** This is still
the debug-only development preview of D21/D28 (the shell is not in Release builds), not the final UI or store text.

Owner decision D36 (2026-12-07): «نام زیرش هم 2Tell بشه دیزاین بخش تماس و کانتکت ها و روز شبش دقیقا میخام هماهنگ با
ایفون باشه» (the name under the icon should be 2Tell; the calls and contacts screens and their day/night should match
the iPhone exactly). This note says how the iPhone shell follows Apple's Human Interface Guidelines for those screens,
what was left out and why, and how light and dark work. Android's screens are unchanged apart from the name (D37 is
the Android agent's).

## 1. The name
The home-screen name is `2Tell` on both phones: iOS `CFBundleDisplayName` (project.yml and project-contacts.yml, not
localized), Android `app_name` in `values` and `values-fa`, the lab activity `2Tell Lab`. The product name inside the
apps (`app.name`, `shell_app_name` and every shell text that named "SIM Companion") is `2Tell` in all seven
languages. Bundle ids, package names, the codename `sim-companion`, type names, the Xcode target and scheme, log tags
and dated records are unchanged (D01 is open). `scripts/check-l10n.py` treats `2Tell`, spelled exactly so, as the
app's own name; any other spelling of it and the earlier project's "2tell-old" stay on the deny-list.

## 2. Screens and the HIG pieces they use
Only system components, system colours, SF Symbols and Dynamic Type text styles. No Apple artwork, screenshots or
sounds were copied; Apple's apps were followed for layout and behaviour only.

| Screen | As on the iPhone | System pieces |
|---|---|---|
| Calls (Recents) | Large title; All / Missed as a segmented control in the navigation bar (not drawn without a call log, §5); search under the title; a plain list. A row: a small symbol before an outgoing call only, the name or number (missed and declined calls in the system red), under it the kind's word ("Missed call", "Outgoing call", …) and the SIM when there are two, at the trailing edge the time and an info button. A tap calls back; the info button opens the details. | `List` (`.plain`), `NavigationStack` large title, `ToolbarItem(.principal)` with `Picker(.segmented)`, `.searchable`, `.refreshable`, `info.circle`, `.contextMenu` |
| Time column | Today's time, "Yesterday", the weekday within the last week, else the short date. | `ListTimeStyle` decides on `Calendar.current`; `Date.formatted` writes it in the iPhone's locale |
| Keypad | The number large at the top (left to right, grouped), round grey keys with their digit and the letters under it in a 3×4 grid, the green call button under the 0, Delete to its trailing side once something is typed. | `Grid`, system grey (`systemGray5`), `systemGreen`, `phone.fill`, `delete.backward`, `PasteButton`, `.sensoryFeedback(.selection)` |
| Contacts | Large title, search, a plain list of names under the system's section headers, the letters as a section index on iOS 26. | `List` (`.plain`), `Section` headers, `.sectionIndexLabel` / `.listSectionIndexVisibility` inside `#available(iOS 26)` |
| Contact details | A large grey monogram, the name and organization, a row of round Message and Call buttons, then an inset-grouped section of numbers, each with its type above it; a number's row calls it, its context menu offers Call, Message and Copy number. | `List` (`.insetGrouped`), `Menu` (a choice when a contact has several numbers), `Color.gradient` on `systemGray`, `.contextMenu`, `.accessibilityAction` |
| A number that is no contact's | The same screen with a person symbol in the monogram and the number as the title. | as above |

Kept from the shell as it was (D21 honesty rules): the "In testing" pills above the lists and the keypad, the note
that calls go out on the Android phone's SIM and that for now you talk on the Android phone, a feature's reason where
it is not offered (an action that is not offered is not drawn; its reason is listed once), the sample banner on every
tab and sheet, the emergency-number route to the iPhone's own Phone app, the tour anchors (keypad button, link
banner, Settings rows) and the DEBUG-only live path.

Logic outside the views is in `SimCompanionShell` and tested on Linux: `RecentRow.tap` / `hasDetails` /
`directionSymbol`, `KeypadState.showsDelete` and the keypad's letters, `ContactDetail.callTargets` /
`messageTargets` / `reasons`, `ContactsPresenter.numberDetail`, `ListTimeStyle`, and the colour roles below
(`ShellAppearanceTests`, `ListTimeTests`, `PresenterTests`, `ConversationScreenTests`; mutation smoke US21–US28).

## 3. Light and dark
The shell follows the iPhone's appearance setting. Nothing forces dark any more: the `.preferredColorScheme(.dark)` of
the shell root, its sheets and the banners, the preview tab's dark environment and the dark toolbar colour scheme are
gone, and `scripts/check-shell-ui.sh` (class `appearance`, mutation UI4) fails on a forced light or dark look anywhere
in the shell except the sample call picture.

Every colour a shell screen uses is a role (`ShellAppearance.swift`), and every role is one of the iPhone's own
semantic or system colours, which the system resolves for light, dark and Increase Contrast by itself:

| Role | System colour |
|---|---|
| Primary / secondary text, chevrons | `label` / `secondaryLabel`, `tertiaryLabel` (never for words) |
| Accent (links, info button, control tint) | `systemBlue` |
| Missed call, destructive word, failed message | `systemRed` |
| Plain lists and the keypad / card screens / cards and inset-grouped rows | `systemBackground` / `systemGroupedBackground` / `secondarySystemGroupedBackground` |
| Keypad keys, received message bubbles | `systemGray5` |
| Call button / glyph on it and on a monogram / monogram | `systemGreen` / white / `systemGray` |
| Status symbols (success, info, warning, neutral) | `systemGreen`, `systemBlue`, `systemOrange`, `secondaryLabel` |

Status words never take the orange or green (2.2:1 on white): the word is in the primary text colour (the red for
danger) and the symbol carries the tone (`ShellRole.toneText`). The "Nightglass" tokens of D17 stay only where the
colour carries its own background in both appearances: the primary button's gradient and the outgoing message
bubble, the sample and call banners, the Settings icon tiles and the tour's scrim. Cards have no outline, as
inset-grouped sections have none, except under Increase Contrast (the separator).

The call screen stays dark in both appearances, as the iPhone's own call screen is: the live call screen is the
development `InCallView` (unchanged, a protected file), and the sample call picture (`SampleCallPreview.swift`) keeps
`.preferredColorScheme(.dark)` with that reason in its code.

Contrast with the system's documented default values (checked by `ShellAppearanceTests` on every text surface in both
appearances): primary text at least 7:1; secondary text 3.29:1 on the grouped background and 3.44:1 on white in light
(5.9:1 and more in dark); the blue at least 3.6:1 and the red at least 3.18:1. These are the iPhone's own apps'
figures; the dark tokens they replace kept 4.5:1 for every text. Increase Contrast switches the system colours to their
higher-contrast variants. The white phone glyph on the system green is about 2.2:1, as on the iPhone's own keypad; the
button has its VoiceOver label.

## 4. Left out, and why
- **Swipe actions on recents.** The iPhone's swipe deletes a call; this copy of the Android phone's call log is read
  only. Call and Message stay in the row's tap and context menu.
- **A call's length in the row.** The iPhone shows it on the info screen's call history, which this shell does not
  have yet; the row shows the kind's word instead, so a missed call is never colour alone.
- **The family name in bold, contact photos and posters, "my card", add and edit.** The Android phone sends one display
  name and no photos; contacts are read only (spec §18).
- **Video, mail and other buttons on a contact.** The Android phone cannot serve them; no pretend buttons (D21).
- **Separate Favourites and Keypad tabs, voicemail.** The shell keeps its four tabs (Calls, Contacts, Messages,
  Settings) and the floating keypad button: the guided tour points at that button, and Messages and Settings need their
  tabs. Favourites stay a section at the top of Contacts. There is no voicemail.
- **Keys lighting up while touched.** The keys keep the gestures the U9 review settled (tap types, holding 0 types +);
  each key gives the system's selection haptic instead. Changing the gesture model could not be tried on a phone here.
- **"Add number" under a typed number, redial on an empty call button.** Neither has a path in the shell yet.
- **Liquid Glass on content.** Glass stays on the system bars and the floating keypad button, only on iOS 26.

## 5. Recents without the call log, and what counts as seen (D38, branch `claude/nf3-shell`)
Owner decision D38 item 3: when the Android phone does not share its call history, a separate list of missed calls is
shown («فهرست جدا نشان داده شود (پیشنهادی)»).
- **When.** The Android phone's last status does not list `CALL_LOG_SYNC` (its call-log permission is not granted;
  linked or not, the last status counts). Before any status, with the call log served and on the sample phone, Recents
  is as in §2. `RecentsMode.of` decides it.
- **What it shows.** Instead of the call log's rows: a header, "Full call history isn't available", saying that the
  Android phone does not share its call history and that only the missed calls it reported to this iPhone are listed,
  with "Allow it in 2Tell on that phone." under it; then the missed calls this iPhone learned from call events
  (`missed_call`, the store's `missedCalls`, newest first), each drawn as Recents' missed row (red name or number, the
  word "Missed call", the time, the info button; a tap calls back while calling back is offered). The store keeps those
  calls in memory only, so missed calls not seen that an earlier process noted are one line under the rows: "N earlier
  missed calls", "This iPhone no longer holds who called or when." There is nothing to filter: the All / Missed control
  is not drawn; search matches the rows (the line is hidden while searching). Empty: "No missed calls", or, when the
  Android phone shares no call events either, "Not shared by your Android phone" with the reason the call controls give. Not linked now: the
  reason above the list, the calls held stay. `RecentsPresenter.missedList` decides every row, line and state.
- **Seen (NF-3).** A missed call counts as seen once the list that shows it is on screen with the app in front and
  nothing over it: the call log's Recents sees the calls whose row its sync brought; the list of their own sees every
  missed call not seen, the earlier line included, also one that comes in while it is on screen (no notice then, as a
  text in an open thread). A Recents that shows the other mode sees nothing it does not show. Both lists, and the
  shell's threads, are counted by the same `ShownScreens` as the development views (`ShellReadScreens`, through
  `LiveShellSource` to `PhoneCenter`); the shell's keypad, composer, pair, link details and tour cover them. The sample
  phone reads its own made-up store by the same rule, in memory only: a thread shown lowers its unread count and the
  Messages badge, its Recents sees the made-up missed call, nothing reaches the live phone or the app icon badge, and a
  new sample phone starts unread again. The rule and its tests: `docs/workstreams/WS-NF3.md` §14 and §15.
- **Strings.** Four new Shell keys (`recents.missed_only.title`, `.detail`, `.earlier` (plural), `.earlier.detail`) in
  all seven languages; Persian for the owner's review, the others drafts (`docs/l10n/REVIEW.md`).

## 6. Open risks
- None of this has run on a phone: the screens compile in CI's macOS job only, and no screenshots were taken (owner:
  «عکس گرفته نشه»). How the segmented control fits the navigation bar at the largest text sizes, and how the round
  buttons and menus feel, are unchecked.
- The list of missed calls without a call log (§5) has not been seen on a phone either; whether its header reads well
  above the rows at the largest text sizes is unchecked. A search that hides a row does not keep that call unseen.
- A tap on a recent call now calls back (it opened the details before, U9). That is the iPhone's behaviour; it also
  means an accidental tap places a call while calling back is offered.
- The translations of the changed texts (the product name) are machine drafts like the rest (`docs/l10n/REVIEW.md`).
