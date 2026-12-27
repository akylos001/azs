//! Test root: pulls in unit, UI and integration tests.
const std = @import("std");

test {
    _ = @import("src/sys.zig");
    _ = @import("src/ui/color.zig");
    _ = @import("src/ui/canvas.zig");
    _ = @import("src/ui/font.zig");
    _ = @import("src/ui/icons.zig");
    _ = @import("src/ui/icons.zig");
    _ = @import("src/ui/layout.zig");
    _ = @import("src/ui/widgets.zig");
    _ = @import("src/ui/roll.zig");
    _ = @import("src/notification/view.zig");
    _ = @import("src/launcher/launcher.zig");
    _ = @import("src/theme/theme.zig");
    _ = @import("src/config/config.zig");
    _ = @import("src/launcher/desktop.zig");
    _ = @import("src/launcher/icons.zig");
    _ = @import("src/launcher/search.zig");
    _ = @import("src/launcher/launch.zig");
    _ = @import("src/panel/status.zig");
    _ = @import("src/panel/metrics.zig");
    _ = @import("src/panel/apps.zig");
    _ = @import("src/settings/model.zig");
    _ = @import("src/settings/view.zig");
    _ = @import("src/notification/store.zig");
    _ = @import("src/wayland/client.zig");
    _ = @import("tests/unit/desktop_test.zig");
    _ = @import("tests/unit/config_test.zig");
    _ = @import("tests/unit/status_test.zig");
    _ = @import("tests/unit/notification_test.zig");
    _ = @import("tests/ui/render_test.zig");
    _ = @import("tests/ui/fallback_test.zig");
    _ = @import("tests/unit/scale_test.zig");
    _ = @import("tests/unit/bar_test.zig");
    _ = @import("tests/integration/shell_test.zig");
}
