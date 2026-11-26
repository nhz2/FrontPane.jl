# The default font. It is read while this file is included, so it comes after
# everything that reading a font needs.

# The DejaVu release is an artifact (see Artifacts.toml), installed together
# with the package. The font is read here, while the package is precompiled,
# and stored with the compiled package: nothing looks for the artifact when a
# program runs, so a compiled program does not need it, and `juliac --trim`
# does not have to follow the artifact lookup.
const DEFAULT_FONT = Font(joinpath(artifact"DejaVu", "dejavu-fonts-ttf-2.37", "ttf", "DejaVuSans.ttf"))
