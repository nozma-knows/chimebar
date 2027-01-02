# Executed by dmgbuild with the two paths passed via -D.
def create_hook(mount_point, options):
    # Also catch a competing mount between preflight and image creation.
    if mount_point != "/Volumes/" + options["volume_name"]:
        raise RuntimeError(f"Unexpected installer mount path: {mount_point}")


files = [defines["app"]]
symlinks = {"Applications": "/Applications"}
icon = defines["app"] + "/Contents/Resources/Chimebar.icns"
background = defines["art"] + "/installer.png"
# Finder includes its title bar in the window bounds, outside the 580 × 358 artwork.
window_rect = ((160, 160), (580, 390))
icon_locations = {"Chimebar.app": (150, 182), "Applications": (430, 182)}
icon_size = 96
text_size = 14
format = "UDZO"
