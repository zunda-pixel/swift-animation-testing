#if !os(macOS)
    @main
    enum UnsupportedPlatform {
        static func main() {
            print("animation-testing runs on the macOS host.")
        }
    }
#endif
