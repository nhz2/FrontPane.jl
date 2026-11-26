using OpenWindows
using Artifacts: artifact_hash, artifact_path
using Colors
using Colors: N0f8
using Logging
using Test
using OpenWindows.LibVulkan
using Base.ScopedValues: @with
using OpenWindows: @vkout, @vkstruct, @vkcheck, @vklist, VkChain, VkView, VkCView, clear_value

# Set OPENWINDOWS_TEST_VALIDATION=true to run everything under the Vulkan
# validation layers (they must be installed) and fail on anything they report.
# Set OPENWINDOWS_TEST_DISPLAY=true to also open real windows.
get(ENV, "OPENWINDOWS_TEST_MAIN_THREAD_DRIVER", "false") == "true" && (OpenWindows.MAIN_THREAD_DRIVER[] = true)
const VALIDATION = get(ENV, "OPENWINDOWS_TEST_VALIDATION", "false") == "true"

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
    @testset "OpenWindows" begin
        include("namespaced_enum.jl")
        include("events.jl")
        include("vkchain.jl")
        @testset "font" begin
            include("font/sfnt.jl")
            include("font/layout.jl")
            include("font/gpos.jl")
            include("font/render.jl")
        end
        include("drawing.jl")
        include("text.jl")
        include("widgets.jl")
        get(ENV, "OPENWINDOWS_TEST_DISPLAY", "false") == "true" && include("onscreen.jl")
    end
end
@testset "no warnings or errors were logged" begin
    @test isempty(logger.problems)
end
