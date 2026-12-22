"""
    FrontPane

A small hardware and platform layer for desktop applications that mix a
custom Vulkan 3D scene with a 2D user interface drawn on top of it.

- [`open_window`](@ref) opens a window with Vulkan ready to use, or a headless
  software-rendered one for tests. `close(window)` releases it.
- [`begin_drawing!`](@ref), [`add_to_atlas!`](@ref), [`push_clip!`](@ref),
  [`draw_tri!`](@ref), [`pop_clip!`](@ref) and [`end_drawing!`](@ref) draw
  textured, colored triangles.
- [`begin_commands!`](@ref), [`begin_pass!`](@ref), [`draw_gui!`](@ref),
  [`end_pass!`](@ref) and [`submit_commands!`](@ref) take the place of
  `end_drawing!` in an application that records Vulkan commands of its own:
  a 3D scene under the interface, or any render passes it likes.
- [`GPUBuffer`](@ref), [`GPUPipeline`](@ref) and [`draw_pipeline!`](@ref)
  draw that scene; data gets to and from a buffer through a
  [`CPUBuffer`](@ref), which [`write_buffer!`](@ref), [`read_buffer!`](@ref)
  and [`read_buffer`](@ref) copy into and out of on the CPU, and
  [`copy_buffer!`](@ref) copies to and from in a frame ([`fill_buffer!`](@ref)
  fills a buffer there). Its textures, each a
  [`GPUTexture`](@ref) (made from colors or numbers, such as `Float16`s, or
  drawn to) or an image view of
  your own in a [`TextureSlot`](@ref), are found by shaders by their index
  in one array, and the samplers that say how to look them up
  ([`SAMPLER_LINEAR`](@ref) and the rest, and yours in a
  [`SamplerSlot`](@ref)) in another. Both are bound once for a frame, and
  [`FrontPane.pipeline_layout`](@ref) also gives them to pipelines made with
  Vulkan itself.
- [`draw_text!`](@ref) draws text with a [`Font`](@ref), and
  [`measure_text`](@ref) measures it from the font alone; each window has a
  default one. Text is drawn and measured one line at a time.
- [`poll_events!`](@ref) and [`wait_events!`](@ref) fill `window.events` with
  [`Event`](@ref)s. All of this can be called from any task on any thread;
  the OS-facing work happens on a thread that FrontPane manages itself.
"""
module FrontPane

using Artifacts: Artifacts, @artifact_str
using Base.ScopedValues: ScopedValue
using Colors: Colors, Colorant, Color, RGB, RGBA, BGRA, HSV, Gray, gray, N0f8
using Colors.FixedPointNumbers: Normed
using SHA: sha256
using StringViews: StringView
# Whether this system's windows are X11 or Wayland ones: Linux and the BSDs,
# but not macOS, which `Sys.isbsd()` counts as a BSD. Both use the system's
# own libraries, which nothing loads until a window is opened.
const X11_OR_WAYLAND = Sys.islinux() || (Sys.isbsd() && !Sys.isapple())
using FileWatching: FileWatching
using glslang_jll: glslang_jll
using Libdl: Libdl
include("libvulkan.jl")
using .LibVulkan

export open_window, WindowSettings, begin_drawing!, end_drawing!, request_frame_info!, FrameInfo, Commands, begin_commands!, begin_pass!, draw_gui!,
       end_pass!, submit_commands!, add_to_atlas!, draw_image!, draw_texture!, push_clip!,
       pop_clip!,
       draw_tri!, poll_events!, wait_events!, should_close, should_close!, feed_button!,
       feed_text!, feed_composition!, feed_mouse_position!, feed_scroll!, feed_drag!, feed_drag_end!, feed_drop!, feed_file_dialog!, feed_close!, feed_visible!, feed_frame_info!, feed_time!, sleep_until,
       feed_key!, feed_click!, feed_locked_motion!, feed_focus!, lock_mouse!, locked_motion,
       use_button!, use_checkbox!, use_slider!, use_choice!, use_text_field!, use_text_area!, use_color_picker!,
       use_scroll!,
       use_file_picker!, use_file_dialog!,
       screenshot, write_png,
       set_cursor!, start_text_input!, stop_text_input!, get_clipboard, set_clipboard!,
       get_clipboard_paths, set_clipboard_paths!,
       Cursor, Cursors, Gui,
       Window, Event, EventTag, EventTags, Button, Buttons, ButtonSet, Vertex, Rect, PixelRect,
       GPUBuffer, CPUBuffer, GPUPipeline, GPUTexture, TextureSlot, SamplerSlot,
       SAMPLER_NEAREST, SAMPLER_LINEAR, SAMPLER_ANISOTROPIC, SAMPLER_NEAREST_REPEAT, SAMPLER_LINEAR_REPEAT,
       SAMPLER_ANISOTROPIC_REPEAT, SAMPLER_SHADOW, write_buffer!, read_buffer!, read_buffer, copy_buffer!, fill_buffer!, write_texture!, is_srgb, draw_pipeline!, @glsl_file, compile_glsl, GLSLError,
       Font, JULIAMONO, DEJAVU_SANS, font_metrics, draw_text!, measure_text, measure_ink, clear_atlas!, draw_rect!,
       ID, Style, WidgetResult, label!, button!, checkbox!, slider!, choice!, text_field!, selectable_label!,
       TextArea, set_text!, append_text!, text_area!, selectable_text!, text_area_height,
       color_picker!, begin_scroll!, end_scroll!, scroll!, push_overlay!, pop_overlay!, drop_target!,
       file_picker!, open_file_dialog!, FileDialogResult,
       background!, block_mouse!, over_gui, wants_mouse, wants_keyboard, hovered, pressed, shortcut_pressed, scrolled, dragged,
       pixel_rect, relative_rect, text_box, ink_box, font_px,
       Rows, row!, inset, cut_top, cut_bottom, cut_left, cut_right, split_columns, split_rows

public LibVulkan, @vkcheck, @vkout, @vklist, @vkstruct, VkChain, VkView, VkCView, VulkanFunctions, vulkan_result_name, clear_value,
       copy_to_mapped!, copy_from_mapped!, memory_type, pipeline_layout, texture_set_layout, texture_set,
       device_extension_names, PlatformError, HEADLESS, SOFTWARE, VALIDATION, FRAME_LIMIT

include("namespaced_enum.jl")
include("vulkan.jl")
include("vkchain.jl")
include("drivers.jl")
include("layers.jl")
include("events.jl")
include("platform.jl")
@static if X11_OR_WAYLAND
    include("backends/x11.jl")
    include("backends/dbus.jl")
    include("backends/wayland.jl")
elseif Sys.iswindows()
    include("backends/win32.jl")
elseif Sys.isapple()
    include("backends/cocoa.jl")
end
include("glsl.jl")
include("renderer.jl")
include("gui/layout.jl")
include("png.jl")
include("font/types.jl")
include("font/api.jl")
include("font/sfnt.jl")
include("font/gpos.jl")
include("font/gsub.jl")
include("font/bitmaps.jl")
include("font/layout.jl")
include("font/outlines.jl")
include("font/raster.jl")
include("font/render.jl")
include("font/colr.jl")
include("font/default.jl")     # reads a font, so after the rest
include("gui/atlas.jl")
include("gui/gui.jl")
include("window.jl")
# What Vulkan's functions take as their first argument, for the driver of the
# window they are called for (see "Which driver a call goes to" in vulkan.jl).
_vk_table(g::Graphics) = g.vk::VulkanFunctions
_vk_table(window::Window) = _vk_table(window.graphics)
_vk_table(commands::Commands) = _vk_table(commands.window)
_define_vulkan_methods(Union{VulkanFunctions,Graphics,Window,Commands})
include("scene.jl")
include("gui/text.jl")
include("gui/shapes.jl")
include("gui/widgets.jl")
include("gui/widgets/label.jl")
include("gui/widgets/button.jl")
include("gui/widgets/checkbox.jl")
include("gui/widgets/slider.jl")
include("gui/widgets/choice.jl")
include("gui/clusters.jl")
include("gui/widgets/text_field.jl")
include("gui/widgets/selectable_label.jl")
include("gui/text_area_state.jl")
include("gui/widgets/text_area.jl")
include("gui/widgets/color_picker.jl")
include("gui/widgets/scroll.jl")
include("gui/widgets/file_picker.jl")
include("precompile.jl")

end # module FrontPane
