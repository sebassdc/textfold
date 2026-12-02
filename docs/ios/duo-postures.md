# Reading across the iPhone Duo hinge

Keep the passage, zoom level and draft as the reader moves the device. Choose panes from the active division and usable area. A partially open hinge has two useful arrangements even at the same measured angle.

| Actual geometry | Reading interaction | Acceptance check |
|---|---|---|
| Closed, upright | One reading column. Evidence, original and notes are reachable with one tap. | Read a takeaway, open its quotation, return to the same passage and level. |
| Closed, either landscape | Put the most-used controls within reach and preserve vertical room for text. | With a larger font and keyboard visible, edit a note and dismiss the keyboard through an accessible control. |
| Partially open, vertical division (book) | Put the passage on one page and its source, original PDF or notes on the other. Keep body text, selections and controls clear of the fold. | Select evidence, change detail, alternate companion content, rotate or close. Verify the quote, selected unit and note ID after each step. |
| Partially open, horizontal division (laptop) | Keep the passage visible above. Use the lower portion for the active source, notes or questions. Restore the passage after dismissing the keyboard. | Type a draft, rotate or fold before saving, reopen the draft and compare its exact contents. Check focus order and the insertion point. |
| Fully open, upright or either landscape | Offer a continuous page and a user-selected comparison when both panes fit. Preserve text size when adding a pane. | Open and dismiss the original, traverse citations and return to the same passage. At a large accessibility text size, verify every action remains reachable. |
| Continuous hinge motion and interrupted tasks | Keep one live reader through resizing. Change arrangement when the system reports a division. | Sweep through intermediate angles during zoom, PDF viewing, selection and editing. Reverse direction and check for duplicate writes or lost state. |

## Simulator reference

On iOS 27.2 the simulator returned a 466 × 678 point screenshot closed and 669 × 951 open in portrait. Both landscape orientations reversed those dimensions. A separate SwiftUI app queried `GeometryProxy.reservedRegions(kind: .division)`. Partially open in portrait, the returned division was 669 × 40 points and horizontal. In both landscape orientations it was 40 × 669 and vertical. Closed and fully open returned no active division in any supported orientation. These measurements describe this runtime. Read the live region in the product.

The existing WKWebView research app displayed the same paper, saved note count and note body in the accessibility snapshot for all nine cases. The test also reopened the note after terminating and relaunching the research app. This establishes a baseline for a saved whole-document note. Verify in-progress drafts, source selections and pane placement separately on each shipping build using the [posture test](../../tools/ios-posture-check/).
