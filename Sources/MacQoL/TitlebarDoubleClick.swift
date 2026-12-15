/// Recognizes a double-click on a window's title bar: both clicks have to be on it.
///
/// For macOS, any two quick clicks in about the same place are a double-click. Switching to a browser tab and
/// clicking the × that appears under the mouse is one too, and just then the browser is busy with the new tab
/// and may not name what was clicked. So it's the first click, made while nothing was changing, that has to be
/// on the title bar as well.
struct TitlebarDoubleClick<Window> {
    private let isSame: (Window, Window) -> Bool
    private var firstClick: Window?

    init(isSame: @escaping (Window, Window) -> Bool) {
        self.isSame = isSame
    }

    /// The mouse went down for the `clickCount`th time in a row. Returns the window if that completes a
    /// double-click on its title bar; a fourth click completes another one. `titlebarWindow` looks up the window
    /// whose title bar was clicked, if any, and is only asked if it matters.
    mutating func mouseDown(clickCount: Int, titlebarWindow: () -> Window?) -> Window? {
        let first = firstClick
        firstClick = nil
        guard clickCount % 2 == 0 else {
            firstClick = titlebarWindow()
            return nil
        }
        guard let first, let window = titlebarWindow(), isSame(first, window) else { return nil }
        return window
    }

    /// Forgets a first click, when clicks are none of MacQoL's business for now.
    mutating func reset() {
        firstClick = nil
    }
}
