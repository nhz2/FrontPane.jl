using FrontPane
using Aqua: Aqua
using Artifacts: artifact_hash, artifact_path, artifact_exists
using Downloads: download
using Pkg.Artifacts: create_artifact, download_artifact
using SHA: sha256
using Colors
using Colors: N0f8
using FreeType: FreeType
using Logging
using Random
using Test
using FrontPane.LibVulkan
using Base.ScopedValues: @with
using FrontPane: @vkout, @vkstruct, @vkcheck, @vklist, VkChain, VkView, VkCView, clear_value

# Set FRONTPANE_TEST_VALIDATION=true to run everything under the Vulkan
# validation layer, which comes with FrontPane, and fail on anything it reports.
# Set FRONTPANE_TEST_DISPLAY=true to also open real windows.
# Set FRONTPANE_TEST_GPU=true to draw the headless windows with the GPU driver
# (KosmicKrisp on macOS, the system's on Linux and Windows) instead of Lavapipe.
# Set FRONTPANE_TEST_SYSTEM_FONTS=true to also check the outlines and rendering
# of every glyph of the system's fonts (those fontconfig lists) against
# FreeType's; faster with threads (julia -t).
get(ENV, "FRONTPANE_TEST_MAIN_THREAD_DRIVER", "false") == "true" && (FrontPane.MAIN_THREAD_DRIVER[] = true)
const VALIDATION = get(ENV, "FRONTPANE_TEST_VALIDATION", "false") == "true"
const GPU = get(ENV, "FRONTPANE_TEST_GPU", "false") == "true"

struct CountingLogger <: AbstractLogger
    parent::AbstractLogger
    problems::Vector{String}
end
Logging.min_enabled_level(logger::CountingLogger) = Logging.min_enabled_level(logger.parent)
Logging.shouldlog(logger::CountingLogger, args...) = Logging.shouldlog(logger.parent, args...)
function Logging.handle_message(logger::CountingLogger, level, message, args...; kwargs...)
    level >= Logging.Warn && push!(logger.problems, string(message))
    return Logging.handle_message(logger.parent, level, message, args...; kwargs...)
end

include("helpers.jl")

logger = CountingLogger(current_logger(), String[])
with_logger(logger) do
    @testset "FrontPane" begin
        @testset "Aqua" begin
            # KosmicKrisp_jll is only loaded on Apple silicon Macs.
            Aqua.test_all(FrontPane; stale_deps = (; ignore = [:KosmicKrisp_jll]))
        end
        include("namespaced_enum.jl")
        include("events.jl")
        include("vkchain.jl")
        @testset "font" begin
            include("font/sfnt.jl")
            include("font/layout.jl")
            include("font/gpos.jl")
            include("font/outlines.jl")
            include("font/render.jl")
            include("font/color.jl")
            include("font/colr.jl")
            include("font/bitmaps.jl")
        end
        include("png.jl")
        include("drawing.jl")
        include("validation.jl")
        include("text.jl")
        include("widgets.jl")
        include("text_area.jl")
        include("enabled.jl")
        get(ENV, "FRONTPANE_TEST_DISPLAY", "false") == "true" && include("onscreen.jl")
    end
end
@testset "no warnings or errors were logged" begin
    @test isempty(logger.problems)
end
# A window left open keeps its device, and the driver's threads, to the end of
# the process, which on Windows under the validation layer was seen to hang
# there instead of exiting.
@testset "every window was closed" begin
    @test isempty(FrontPane.OPEN_WINDOWS)
end
