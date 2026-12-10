# Folder Picker Alignment

The folder buttons in Add Site, Edit Site, Cron, and Supervisor are shorter than the adjacent single-line fields. Match the button height to the field's 48 logical-pixel outline under the current app theme. Align the top edges so field validation messages do not move or stretch the button.

## Approaches

- Use an explicit button height at the four call sites, based on Flutter's `kMinInteractiveDimension`, which also sizes the field's leading-icon slot. This keeps the existing field layout and the button's horizontal padding.
- Stretch the row's children to the same height. This would include validation messages below the field and resize the button when a message is shown.

Use the first approach. Keep the existing icons, labels, horizontal gaps, validators, and picker callbacks. Do not change other button sizes or the inline Browse action in Settings. No new dependencies, native picker runs, or host service changes are needed to verify the layout.
