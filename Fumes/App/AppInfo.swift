/// The one place the product name is written.
///
/// A rename must not be able to leave half the app saying something else, as
/// the last one did. It lived on `MenuBarController` before, which meant the
/// popover, the onboarding window and the launch log each spelled it out again
/// rather than reach across to the menu bar for it.
///
/// Deliberately separate from the Application Support directory name in
/// `FumesCore`. That one is a path users have data sitting in, so renaming the
/// product must not move it.
enum AppInfo {
    static let name = "Fumes"
}
