# dmgbuild settings for StageInsert macOS installer DMG.
# Expected defines (-D):
#   app         -> path to StageInsert.app
#   background  -> path to dmg-background.png (dmgbuild pairs @2x automatically)
#   volume_icon -> path to StageInsert.icns

format = "UDZO"

files = [defines["app"]]
symlinks = {"Applications": "/Applications"}

badge_icon = None
icon = defines["volume_icon"]
background = defines["background"]

window_rect = ((200, 200), (660, 400))
default_view = "icon-view"

show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False

arrange_by = None
grid_offset = (0, 0)
grid_spacing = 100
scroll_position = (0, 0)

label_pos = "bottom"
text_size = 13
icon_size = 128

icon_locations = {
    "StageInsert.app": (185, 188),
    "Applications": (475, 188),
}
