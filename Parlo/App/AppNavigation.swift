import Observation

/// Navigation state for one window. Each window owns its own instance, so
/// opening Settings in one window leaves the others alone.
@Observable
final class AppNavigation {
    var isShowingSettings = false
}
