# Executed by dmgbuild with the two paths passed via -D.
files = [defines["app"]]
symlinks = {"Applications": "/Applications"}
icon = defines["app"] + "/Contents/Resources/AgentPulse.icns"
background = defines["art"] + "/installer.png"
window_rect = ((160, 160), (600, 360))
icon_locations = {"AgentPulse.app": (156, 222), "Applications": (444, 222)}
icon_size = 96
text_size = 14
format = "UDZO"
