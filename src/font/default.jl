# The bundled fonts. They are read while this file is included, so it comes
# after everything that reading a font needs.

# The JuliaMono and DejaVu releases are artifacts (see Artifacts.toml),
# installed together with the package. The fonts are read here, while the
# package is precompiled, and stored with the compiled package: nothing looks
# for the artifacts when a program runs, so a compiled program does not need
# them, and `juliac --trim` does not have to follow the artifact lookup.
const DEFAULT_FONT = Font(joinpath(artifact"JuliaMono", "JuliaMono-Regular.ttf"))

"""
    DEJAVU_SANS :: Font

The bundled DejaVu Sans Book, a proportional sans-serif face that also covers
Greek, Cyrillic and a wide range of mathematical symbols and arrows. Give it
to `open_window(font = DEJAVU_SANS)` for proportional text in place of the
monospaced [`default_font`](@ref).
"""
const DEJAVU_SANS = Font(joinpath(artifact"DejaVu", "dejavu-fonts-ttf-2.37", "ttf", "DejaVuSans.ttf"))
