# The Window type and the public API.

"""
    Window

A window, created by [`open_window`](@ref) and released by `close(window)`.

A window is not thread-safe: use it from one task at a time. It does not
matter which thread that task runs on. The only functions that may be called
from other tasks while the window is in use are [`should_close`](@ref),
[`should_close!`](@ref), [`feed_button!`](@ref), [`feed_text!`](@ref),
[`feed_composition!`](@ref), [`feed_mouse_position!`](@ref),
[`feed_locked_motion!`](@ref), [`feed_scroll!`](@ref), [`feed_drag!`](@ref),
[`feed_drag_end!`](@ref), [`feed_drop!`](@ref), [`feed_visible!`](@ref),
[`feed_frame_info!`](@ref), [`feed_close!`](@ref) and [`feed_time!`](@ref).

# The clock
Every window has a clock: nanoseconds since it was opened, as an `Int64`. All
times in FrontPane are on it: `window.time` and `window.dt`, `event.time`, the
`time` of a [`FrameInfo`](@ref), and the deadlines of [`wait_events!`](@ref)
and [`sleep_until`](@ref). An on-screen window's clock is real time. A headless
window's clock only moves when [`feed_time!`](@ref) is called, so a test decides
exactly when what happens; a wait on it ends when enough time has been fed.

# Public fields
- `events::Vector{Event}`: the event queue. [`poll_events!`](@ref) and
  [`wait_events!`](@ref) append to it, and [`begin_drawing!`](@ref) moves
  everything in it to `frame_events`, leaving it empty. Otherwise it only
  changes when you remove events from it.
- `frame_events::Vector{Event}`: the events of the current frame, which
  [`begin_drawing!`](@ref) took from `events`. This is the input the widgets
  react to, so events removed from `events` before then are not seen by
  them. Most applications look at neither: [`pressed`](@ref), [`scrolled`](@ref) and [`dragged`](@ref) answer
  for the frame, and leave out what the widgets take.
- `size::Tuple{Int,Int}`: `(width, height)` of the drawable area in pixels.
  Updated by [`begin_drawing!`](@ref) and constant until the next call.
- `buttons::ButtonSet`: the buttons that are held down, as of the newest event
  that has been polled. It is the `buttons` of the last element that
  [`poll_events!`](@ref) or [`wait_events!`](@ref) appended to `events`, so it
  only changes when one of those is called.
- `visible::Bool`: whether any of the window can be seen, as of the newest
  event taken in; `true` for a new window. It is `false` while the window is
  minimized, and frames are not drawn then. See `EventTags.visibility` under
  [`Event`](@ref).
- `mouse::Tuple{Float64,Float64}`: `(x, y)` of the mouse in pixels, as of that
  same event; both `NaN` while the mouse is not over the window. While the
  mouse is locked, it stays where it was locked.
- `focused::Bool`: whether the window has the keyboard, as of the newest
  event taken in. An on-screen window starts without it, until the window
  system gives it the keyboard; a headless window starts with it. See `EventTags.focus` under [`Event`](@ref).
- `mouse_locked::Bool`: whether the application has locked the mouse, with
  [`lock_mouse!`](@ref).
- `scale::Float64`: how many pixels correspond to one unit of the size that
  was requested from the OS (2.0 on a typical high-DPI display). Updated
  together with `size`.
- `time::Int64`: the window's clock when this frame began, in nanoseconds.
  Updated together with `size`.
- `frame::Int`: the number of this frame, counted by [`begin_drawing!`](@ref)
  from 1.
- `dt::Int64`: the time between the beginnings of the previous frame and this
  one, in nanoseconds; for the first frame, since the window was opened.
  `window.dt / 1e9` is in seconds. Updated together with `size`.
- `background::RGBA{Float32}`: the color each frame is cleared to. Assignable.
- `cursor::Cursor`: the mouse pointer shape, as last set by [`set_cursor!`](@ref).
- `text_input::Union{Nothing,PixelRect}`: where text is being entered, as last set
  by [`start_text_input!`](@ref); `nothing` when no text is being entered.
- `gui::Gui`: the user-interface state the window owns, including
  `window.gui.font`, the default [`Font`](@ref) for [`draw_text!`](@ref).

# Vulkan fields
These are handles of Vulkan's C API, as `FrontPane.LibVulkan` declares them,
for applications that draw their own 3D scene (see [`end_drawing!`](@ref)).
They are valid until the window is closed.
- `instance::VkInstance`, `physical_device::VkPhysicalDevice`, `device::VkDevice`
- `queue::VkQueue`, `queue_family_index`: the graphics queue FrontPane itself
  submits to. Use it only from the task that owns the window; FrontPane
  submits to it only in its own functions, such as `end_drawing!`.
- `color_format::VkFormat`: the format of the image a frame is drawn to and
  the display shows, and of a [`GPUTexture`](@ref) that is drawn to unless
  it is made with another: `VK_FORMAT_B8G8R8A8_SRGB`, or `VK_FORMAT_R8G8B8A8_SRGB` where the
  window system offers only that. It is an sRGB format, so shaders write
  linear light.
- `depth_format::VkFormat`: the format of the depth image of the window's own
  render pass, the one [`begin_pass!`](@ref) begins: `VK_FORMAT_D32_SFLOAT`,
  on every graphics device.
"""
mutable struct Window
    # Public.
    const events::Vector{Event}
    const frame_events::Vector{Event}
    buttons::ButtonSet
    mouse::Tuple{Float64,Float64}
    visible::Bool
    size::Tuple{Int,Int}
    scale::Float64
    time::Int64
    dt::Int64
    frame::Int
    background::RGBA{Float32}
    cursor::Cursor
    text_input::Union{Nothing,PixelRect}
    const gui::Gui
    const instance::VkInstance
    const physical_device::VkPhysicalDevice
    const device::VkDevice
    const queue::VkQueue
    const queue_family_index::Int
    const color_format::VkFormat
    const depth_format::VkFormat

    # Platform.
    const inbox::Inbox
    const handle::Ptr{Cvoid}                      # C_NULL when headless
    open::Bool

    # Vulkan objects that live as long as the window.
    const graphics::Graphics
    const max_texture_size::Int

    # Vulkan objects that are replaced as needed.
    target::Union{Nothing,Target}
    texture::Union{Nothing,GPUTexture}            # the atlas
    image_texture::Union{Nothing,GPUTexture}      # holds the color images of a frame

    # Whether what the atlas's texture holds is lost, or was never there, so
    # that all of the atlas is uploaded with the next frame, not only the
    # rows that have changed.
    atlas_lost::Bool

    # The frame being built.
    drawing::Bool
    const vertices::Vector{Vertex}
    const batches::Vector{Batch}
    const frame_images::Vector{FrameImage}        # what `draw_image!` copied this frame
    const image_bytes::Vector{UInt8}              # their pixels, RGBA, row after row
    const image_places::Vector{Tuple{Int,Int}}    # where each goes in the shared texture
    image_canvas::Tuple{Int,Int}                  # the part of the texture they take up
    const clips::Vector{NTuple{4,Int32}}
    frames_left::Int                              # until `should_close`; typemax(Int): no limit
    # Where the mouse was before this frame's first event: where the last
    # frame's events left it. Events give positions, so movement is the
    # difference from the one before, and the first one's is from this.
    frame_start_mouse::Tuple{Float64,Float64}
    focused::Bool
    mouse_locked::Bool

    # Frames; see `begin_commands!`.
    pending::Int        # `frame`, from `begin_commands!` until the frame is ended; 0: none
    wants_frame_info::Bool      # `request_frame_info!` was called for this frame
    in_pass::Bool       # a render pass that `begin_pass!` began is in progress
    pass_target::Union{Nothing,GPUTexture}         # the texture it draws to, if it does
    pass_depth::Union{Nothing,GPUTexture}          # ... and the texture of its depths
end

# Windows stay reachable until they are closed, so an on-screen window never
# disappears because the garbage collector ran.
const OPEN_WINDOWS = Set{Window}()
const OPEN_WINDOWS_LOCK = ReentrantLock()

function Base.show(io::IO, window::Window)
    print(io, "Window(")
    if !window.open
        print(io, "closed")
    else
        print(io, window.size[1], "×", window.size[2])
        window.handle == C_NULL && print(io, ", headless")
    end
    print(io, ")")
end

# Some of `open_window`'s defaults can be set for a scope, so that a test or a
# precompile workload can make every window an application opens headless,
# drawn by the software renderer, without a keyword passed through it. A keyword wins over a scoped value.

"""
    FrontPane.HEADLESS

The default of `open_window`'s `headless` keyword, a `ScopedValue{Bool}`:
`false` where it is not set. With [`FrontPane.SOFTWARE`](@ref), it makes every
window an application opens one that a test can use, with no display and no
GPU:

```julia
using Base.ScopedValues: @with
@with FrontPane.HEADLESS => true FrontPane.SOFTWARE => true begin
    app = MyApp()            # opens its window with `open_window()`
    ...
end
```
"""
const HEADLESS = ScopedValue{Bool}(false)

"""
    FrontPane.SOFTWARE

The default of `open_window`'s `software` keyword, a `ScopedValue{Bool}`:
`false` where it is not set. See [`FrontPane.HEADLESS`](@ref).
"""
const SOFTWARE = ScopedValue{Bool}(false)

"""
    FrontPane.VALIDATION

The default of `open_window`'s `validation` keyword, a `ScopedValue{Bool}`:
`false` where it is not set. Set for a scope, it runs every window an
application opens there under the Vulkan validation layer, as a test of the
whole application may want. See [`FrontPane.HEADLESS`](@ref). The
environment variable `FRONTPANE_VALIDATION=true` does the same everywhere.
"""
const VALIDATION = ScopedValue{Bool}(false)

# Whether the environment variable `name` is `true` or `1`. Read when a window
# is opened, not when FrontPane is loaded, so that a compiled program sees the
# variable it is run with.
function _env_flag(name::String)
    value = lowercase(strip(get(ENV, name, "")))
    value in ("", "0", "false") && return false
    value in ("1", "true") && return true
    error(name, " is \"", value, "\"; it turns on with \"true\" or \"1\", and off with \"false\", \"0\" or unset")
end

"""
    FrontPane.FRAME_LIMIT

The default of `open_window`'s `frame_limit` keyword, a `ScopedValue{Int}`:
`typemax(Int)`, no limit, where it is not set. See [`FrontPane.HEADLESS`](@ref).
"""
const FRAME_LIMIT = ScopedValue{Int}(typemax(Int))

# The most pixels an icon's image has on either side. X11 takes the images
# in one request, which holds no more than about 2048×2048, and leaves out
# those that do not fit.
const ICON_LIMIT = 1024

"""
    WindowSettings(; kwargs...)

What a window is opened with: the keywords of [`open_window`](@ref) but
`configure_device`, held in one value, to be made in one place and opened
with in another, or kept to open more windows alike.

```julia
settings = WindowSettings(; title = "Viewer", size = (800, 600), validation = true)
window = open_window(settings)
```

`headless`, `software`, `validation` and `frame_limit` are `nothing` unless
given: the scoped value ([`FrontPane.HEADLESS`](@ref) and the others) where
the window is opened. The keywords are checked here, so that a mistake shows
where the settings are made.

The fields `title`, `size`, `maximized`, `icon`, `headless`, `software`,
`frame_limit`, `background`, `font`, `validation`, `device_extensions`,
`instance_extensions` and `vulkan_version` are what was given, each in one
type: `size` a `Tuple{Int,Int}`, `icon` a copy of each image as a square
`Matrix{RGBA{N0f8}}`, the picture in the middle, the smallest first and none
for no icon, `background` an `RGBA{Float32}`. The device
features and formats are kept sorted into the form Vulkan takes. Make one
with the keywords, not with its fields in order.
"""
struct WindowSettings
    title::String
    size::Tuple{Int,Int}
    maximized::Bool
    icon::Vector{Matrix{RGBA{N0f8}}}
    headless::Union{Nothing,Bool}
    software::Union{Nothing,Bool}
    frame_limit::Union{Nothing,Int}
    background::RGBA{Float32}
    font::Font
    validation::Union{Nothing,Bool}
    device_extensions::Vector{String}
    device_features::VkPhysicalDeviceFeatures
    device_feature_chain::Vector{_VkLink}
    device_formats::Vector{Pair{VkFormat,UInt32}}
    instance_extensions::Vector{String}
    vulkan_version::VersionNumber
end

function WindowSettings(; title::AbstractString = "FrontPane",
                        size::Tuple{Integer,Integer} = (1280, 720),
                        maximized::Bool = false,
                        icon::Union{Nothing,AbstractMatrix,AbstractVector{<:AbstractMatrix}} = nothing,
                        headless::Union{Nothing,Bool} = nothing,
                        software::Union{Nothing,Bool} = nothing,
                        frame_limit::Union{Nothing,Integer} = nothing,
                        background::Colorant = RGBA{Float32}(0, 0, 0, 1),
                        font::Font = JULIAMONO,
                        validation::Union{Nothing,Bool} = nothing,
                        device_extensions::AbstractVector{<:AbstractString} = String[],
                        device_features = (),
                        device_formats = (),
                        instance_extensions::AbstractVector{<:AbstractString} = String[],
                        vulkan_version::VersionNumber = v"1.3")
    width, height = Int(size[1]), Int(size[2])
    (width > 0 && height > 0) || throw(ArgumentError("the window size must be positive, got $size"))
    (frame_limit === nothing || frame_limit >= 1) ||
        throw(ArgumentError("the frame limit must be positive, got $frame_limit"))
    # Everything is brought to one set of types here, so that opening is
    # compiled once, whatever kinds of strings and colors a caller passes.
    basic = Ref(_vk_zero(VkPhysicalDeviceFeatures))
    chain = _VkLink[]
    _add_features!(basic, chain, device_features)
    formats = Pair{VkFormat,UInt32}[]
    _add_formats!(formats, device_formats)
    return WindowSettings(String(title), (width, height), maximized, _icon_images(icon), headless, software,
                          frame_limit === nothing ? nothing : Int(frame_limit),
                          convert(RGBA{Float32}, background), font, validation,
                          String[String(extension) for extension in device_extensions],
                          basic[], chain, formats,
                          String[String(extension) for extension in instance_extensions], vulkan_version)
end

"""
    open_window(; kwargs...) -> Window
    open_window(settings::WindowSettings; configure_device = nothing) -> Window

Open a window and set up Vulkan for it. Close it with `close(window)`, or
open it with [`open_window(body; kwargs...)`](@ref open_window(::Any)), which
closes it for you. The keywords but `configure_device` can be given at once,
as a [`WindowSettings`](@ref).

# Keyword arguments
- `title = "FrontPane"`: the window title.
- `size = (1280, 720)`: the requested `(width, height)`. On high-DPI displays
  the OS may scale this; the true size in pixels is `window.size`.
- `maximized = false`: open the window maximized, filling the screen but for
  its panels and taskbar, as the window manager does it. `size` is then the
  size it goes back to when the user restores it. A headless window has no
  screen to fill, and is `size`.
- `icon = nothing`: the window's icon, in the taskbar and the title bar. An
  image: a matrix of colors with straight alpha, indexed `icon[row, column]`
  from the top-left, at most $ICON_LIMIT pixels on either side. Or a list of
  images at different sizes, such as 16×16, 32×32 and 256×256, for the
  desktop to pick from. One that is not square is centered in a square.
  `nothing` leaves it to the desktop.
- `headless = nothing`: do not create an on-screen window. Everything is drawn to an image that [`screenshot`](@ref)
  can read back, and the only events are the ones fed in with
  [`feed_button!`](@ref), [`feed_text!`](@ref), [`feed_mouse_position!`](@ref),
  [`feed_scroll!`](@ref), [`feed_drag!`](@ref), [`feed_drag_end!`](@ref), [`feed_drop!`](@ref)
  and [`feed_close!`](@ref).
  It needs no display.
- `software = nothing`: render on the CPU with Lavapipe (it comes with
  FrontPane) instead of on a GPU, so no graphics hardware or driver is
  needed. An on-screen window drawn this way has each frame copied to it by
  the CPU, which is much slower than a GPU showing it.

  The two do not depend on each other. Tests and precompile workloads want
  both, `headless = true, software = true`: no display and no GPU.

  An on-screen window is also drawn this way, with a warning, when no GPU has
  what FrontPane needs (see "What every window has" below) and what was
  asked for with `device_extensions` and `device_formats`.
- `frame_limit = nothing`: after this many frames, [`should_close`](@ref)
  turns `true`, so that the application's loop ends. A frame counts when it
  ends, with [`end_drawing!`](@ref) or [`submit_commands!`](@ref), and also
  when [`begin_commands!`](@ref) returns `nothing` because it could not be
  drawn. For running an application's `main` in a test: `typemax(Int)` is no limit.
- `background = colorant"black"`: the color each frame is cleared to.
- `font = JULIAMONO`: the [`Font`](@ref) that [`draw_text!`](@ref) uses
  when it is not given one.
- `validation = nothing`: run the window under the Vulkan validation layer
  (`VK_LAYER_KHRONOS_validation`), which checks every Vulkan call, and log
  what it reports: errors with `@error "Vulkan validation"`, the rest with
  `@warn`. The layer comes with FrontPane; nothing has to be installed for it.
  For development and tests: it makes every call slower. It checks against a
  device that has no more formats than every window has (see below), whatever
  the device at hand can do.
- `device_extensions = String[]`: extra Vulkan device extensions to enable.
  Only a graphics device that has them all is used.
- `device_features = ()`: the Vulkan device features to enable: a feature
  structure, or a tuple of them. A `VkPhysicalDeviceFeatures` holds the
  features of Vulkan 1.0; the others are the structures that go in the `pNext`
  chain of `VkDeviceCreateInfo`, which is built from them here.

  ```julia
  using FrontPane: @vkstruct
  open_window(; device_features = (
      @vkstruct(VkPhysicalDeviceFeatures(samplerAnisotropy = true)),
      @vkstruct(VkPhysicalDeviceVulkan12Features(descriptorIndexing = true)),
      @vkstruct(VkPhysicalDeviceVulkan13Features(synchronization2 = true))))
  ```

  The baseline (see below) is turned on in the structures given, or added to
  them. Asking for a feature the device does not have is an error. Features
  that Vulkan 1.2 and 1.3 made part of the core are given in
  `VkPhysicalDeviceVulkan12Features` and `VkPhysicalDeviceVulkan13Features`,
  not in the structure of the single feature.
- `device_formats = ()`: uses of formats beyond those every window has (see
  below), as pairs of a format and Vulkan's `VK_FORMAT_FEATURE_...` bits. Only
  a graphics device that has them all is used, and FrontPane's functions then
  take them:

  ```julia
  open_window(; device_formats = (
      VK_FORMAT_R32G32B32A32_SFLOAT => VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT |
                                       VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT,  # single floats, mixed and blended into
      VK_FORMAT_D32_SFLOAT => VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT,    # depths, mixed
      VK_FORMAT_R16_SNORM => VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT |
                             VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT))
  ```
- `configure_device = nothing`: a function that is called with the Vulkan
  functions of the instance (a [`VulkanFunctions`](@ref), which Vulkan's
  functions take as their first argument) and the `VkPhysicalDevice` that was
  chosen, before the device is made, and says what else to enable on it. It returns `nothing`, or a named tuple with
  any of `extensions`, `features` and `formats`, which are added to the three
  keywords above. This is the way to use something only where it exists:

  ```julia
  open_window(; configure_device = (vk, physical_device) -> begin
      names = FrontPane.device_extension_names(vk, physical_device)
      "VK_EXT_mesh_shader" in names || return nothing
      (extensions = ["VK_EXT_mesh_shader"],
       features = @vkstruct(VkPhysicalDeviceMeshShaderFeaturesEXT(meshShader = true)))
  end)
  ```
- `instance_extensions = String[]`: extra Vulkan instance extensions to enable.
- `vulkan_version = v"1.3"`: the version of Vulkan to ask for, if it is newer
  than 1.3. An older loader or device gives the version it has.

# What every window has
Only a graphics device with Vulkan 1.3 and the following features is used,
and they are always on, so an application can count on them:
- dynamic rendering (`dynamicRendering`), which [`begin_pass!`](@ref) is, and
  `synchronization2`;
- the addresses of buffers (`bufferDeviceAddress`), which [`GPUBuffer`](@ref)
  is built on;
- `scalarBlockLayout`, with which a block in a shader can be laid out like
  the Julia structure it is filled from;
- `timelineSemaphore` and `samplerAnisotropy`;
- arrays of textures of any length that a shader indexes with any number:
  `descriptorIndexing`, `runtimeDescriptorArray`,
  `shaderSampledImageArrayDynamicIndexing`,
  `shaderSampledImageArrayNonUniformIndexing`,
  `descriptorBindingSampledImageUpdateAfterBind`,
  `descriptorBindingUpdateUnusedWhilePending`,
  `descriptorBindingPartiallyBound` and
  `descriptorBindingVariableDescriptorCount`.

The same goes for formats. The software renderer, which tests run on, can do
nearly everything with every format, and other devices cannot; so a format
can be used only for what is listed here, on every device alike, and what
works in a test works on a user's GPU. FrontPane's functions throw an
`ArgumentError` for any other use, unless the window was opened for it with
`device_formats`:

| Formats (`VK_FORMAT_...`) | Looked up | Mixed, mipmaps | Drawn to | Blended | Storage |
|---|---|---|---|---|---|
| `R8_UNORM`, `R8G8_UNORM`, `R8G8B8A8_SRGB`, `B8G8R8A8_UNORM`, `B8G8R8A8_SRGB`, `A2B10G10R10_UNORM_PACK32`, `R16_SFLOAT`, `R16G16_SFLOAT` | yes | yes | yes | yes | |
| `R8G8B8A8_UNORM`, `R16G16B16A16_SFLOAT` | yes | yes | yes | yes | yes |
| `R16_UNORM`, `R16G16_UNORM`, `R16G16B16A16_UNORM` | yes | | yes | yes | |
| `R32_SFLOAT`, `R32G32_SFLOAT`, `R32G32B32A32_SFLOAT` | yes | | yes | | yes |
| `R8_SNORM`, `R8G8_SNORM`, `B10G11R11_UFLOAT_PACK32`, `E5B9G9R9_UFLOAT_PACK32` | yes | yes (no mipmaps) | | | |
| `R8G8B8A8_SNORM` | yes | yes (no mipmaps) | | | yes |
| `R8_UINT`, `R8G8_UINT`, `R16_UINT`, `R16G16_UINT`, and their `_SINT` | yes | | yes | | |
| `R8G8B8A8_UINT`, `R16G16B16A16_UINT`, `R32_UINT`, `R32G32_UINT`, `R32G32B32A32_UINT`, and their `_SINT` | yes | | yes | | yes |
| `D32_SFLOAT` (`window.depth_format`), `D16_UNORM` | yes | | as depths | | |
| `D32_SFLOAT_S8_UINT` | | | as depths and stencil | | |

"Mixed" is a lookup with a sampler that mixes texels, such as
`SAMPLER_LINEAR`; a format that is not can be looked up with
`SAMPLER_NEAREST` or `texelFetch`, and depths compared with `SAMPLER_SHADOW`.
These are what Vulkan requires of every device, and a few things more that
desktop GPUs and nearly all phones have: the depths of a pass in `D32_SFLOAT`
and in `D32_SFLOAT_S8_UINT`, and all that is listed of `R16_UNORM`,
`R16G16_UNORM` and `R16G16B16A16_UNORM`. Not among them, because many phones
cannot, though desktop GPUs can: mixing the texels of the `_UNORM` formats of
16 bits and of the `_SFLOAT` formats of 32, and blending into the latter. A
window that needs that is opened with `device_formats`.

What is made with Vulkan itself is held to the same with `validation = true`:
the validation layer is told that the device can do no more with a format
than this window has, so it reports an image, a view, a pipeline or a
descriptor set of your own that goes beyond it, on every device. So is
whoever asks the device through the window (`vkGetPhysicalDeviceFormatProperties`
and the like) once it is open; `configure_device` still sees the device as
it is. One thing nobody checks: a shader of your own that looks a texture up
in the window's array with a sampler that mixes texels. The shader picks both
by an index as it runs, so which sampler meets which texture is known neither
when the pipeline is made nor when it draws. Keep to the table there.

`headless`, `software`, `validation` and `frame_limit` that are `nothing`
are what [`FrontPane.HEADLESS`](@ref), [`FrontPane.SOFTWARE`](@ref),
[`FrontPane.VALIDATION`](@ref) and [`FrontPane.FRAME_LIMIT`](@ref) are set to
for the scope the window is opened in: `false`, and no frame limit, where
they are not set. A value given wins over a scoped value.

`validation` that is `nothing` is `true` if either [`FrontPane.VALIDATION`](@ref)
or the environment variable `FRONTPANE_VALIDATION` is.
"""
open_window(; configure_device = nothing, kwargs...) =
    open_window(WindowSettings(; kwargs...); configure_device)

function open_window(settings::WindowSettings; configure_device::F = nothing) where {F}
    headless = something(settings.headless, HEADLESS[])
    software = something(settings.software, SOFTWARE[])
    validation = @something(settings.validation, VALIDATION[] || _env_flag("FRONTPANE_VALIDATION"))
    frames_left = something(settings.frame_limit, FRAME_LIMIT[])
    # Opening a window adds to these, so that `settings` can open more.
    formats = copy(BASELINE_FORMATS)
    for (format, uses) in settings.device_formats
        _add_format!(formats, format, uses)
    end
    v = settings.vulkan_version
    version = max(_vk_version(1, 3), _vk_version(v.major, v.minor))
    return _open_window(settings.title, settings.size..., settings.maximized, settings.icon,
                        headless, software, frames_left,
                        settings.background, settings.font, validation, copy(settings.device_extensions),
                        Ref(settings.device_features), copy(settings.device_feature_chain), formats,
                        configure_device, copy(settings.instance_extensions), version)
end

# The icon as it is kept, and as the window systems are given it: each image
# a copy, in 8-bit sRGB with straight alpha, square, the smallest first.
_icon_images(::Nothing) = Matrix{RGBA{N0f8}}[]
_icon_images(image::AbstractMatrix) = [_icon_image(image)]
function _icon_images(images::AbstractVector{<:AbstractMatrix})
    kept = sort!(Matrix{RGBA{N0f8}}[_icon_image(image) for image in images]; by = image -> size(image, 1))
    for i in 2:length(kept)
        side = size(kept[i], 1)
        side == size(kept[i - 1], 1) && throw(ArgumentError(
            "two of the icon's images are $side×$side once square; give one image at each size"))
    end
    return kept
end
_icon_image(image::AbstractMatrix) =
    throw(ArgumentError("an icon is made of matrices of colors, and this is a $(typeof(image))"))
# One image, made square, as some window systems take only that and others
# stretch it to one: the picture in the middle, transparent pixels at the sides.
function _icon_image(image::AbstractMatrix{<:Colorant})
    isempty(image) && throw(ArgumentError(
        "an icon's image must have pixels, and this one is $(join(size(image), '×'))"))
    maximum(size(image)) <= ICON_LIMIT || throw(ArgumentError(
        "an icon's image is $(join(size(image), '×')); it can be at most $ICON_LIMIT pixels on either side"))
    height, width = size(image)
    side = max(height, width)
    top, left = (side - height) ÷ 2, (side - width) ÷ 2
    pixels = zeros(RGBA{N0f8}, side, side)
    for (x, column) in enumerate(axes(image, 2)), (y, row) in enumerate(axes(image, 1))
        pixels[top + y, left + x] = _rgba8(image[row, column])
    end
    return pixels
end

# The uses of formats an application asks for, added to those a window is to have.
_add_formats!(formats, requests::Union{Tuple,AbstractVector}) =
    foreach(request -> _add_formats!(formats, request), requests)
function _add_formats!(formats, request::Pair{<:Integer,<:Integer})
    format, uses = request
    0 <= format <= typemax(UInt32) || throw(ArgumentError("$format is not a format, a `VK_FORMAT_...`"))
    # The window's formats are kept in the 32 bits of a `VkFormatFeatureFlags`.
    0 <= uses <= typemax(UInt32) || throw(ArgumentError(
        "the uses of a device format are Vulkan's `VK_FORMAT_FEATURE_...` bits; `VK_FORMAT_FEATURE_2_...` " *
        "bits that are not among them (0x" * string(uses; base = 16) * " has some) are not taken: ask " *
        "the device for those in `configure_device`"))
    _add_format!(formats, VkFormat(format), _flags(uses))
    return nothing
end
_add_formats!(formats, request) = throw(ArgumentError(
    "device formats are pairs of a format and what it is used for, such as " *
    "`VK_FORMAT_R16_SNORM => VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT`, not a `$(typeof(request))`"))

# Sort the feature structures an application gives: the one of Vulkan 1.0
# goes to `basic`, the others to `chain`, to be chained to the device's.
_add_features!(basic, chain, features::Tuple) = foreach(feature -> _add_features!(basic, chain, feature), features)
_add_features!(basic, chain, feature::VkPhysicalDeviceFeatures) = (basic[] = feature; nothing)
_add_features!(basic, chain, feature::VkChain) = (push!(chain, _vk_link(VkDeviceCreateInfo, feature)); nothing)
_add_features!(basic, chain, feature) = throw(ArgumentError(
    "device features are Vulkan structures made with `@vkstruct`, such as " *
    "`VkPhysicalDeviceVulkan12Features` or `VkPhysicalDeviceFeatures`, not a `$(typeof(feature))`"))

# What `configure_device` returned.
_add_request!(extensions, basic, chain, formats, ::Nothing) = nothing
function _add_request!(extensions, basic, chain, formats, request::NamedTuple)
    all(in((:extensions, :features, :formats)), keys(request)) || throw(ArgumentError(
        "`configure_device` returns `nothing` or a named tuple with `extensions`, `features` and `formats`, " *
        "not one with $(keys(request))"))
    haskey(request, :formats) && _add_formats!(formats, request.formats)
    if haskey(request, :extensions)
        for extension in request.extensions
            String(extension) in extensions || push!(extensions, String(extension))
        end
    end
    haskey(request, :features) && _add_features!(basic, chain, request.features)
    return nothing
end

"""
    open_window(body; kwargs...)
    open_window(body, settings::WindowSettings; configure_device = nothing)

Open a window as `open_window` does, call `body(window)`, and
close the window when `body` returns or throws. Returns what `body` returns.

```julia
open_window(; title = "Hello") do window
    while !should_close(window)
        begin_drawing!(window)
        end_drawing!(window)
    end
end
```
"""
open_window(body; configure_device = nothing, kwargs...) =
    open_window(body, WindowSettings(; kwargs...); configure_device)

function open_window(body, settings::WindowSettings; configure_device = nothing)
    window = open_window(settings; configure_device)
    try
        return body(window)
    finally
        close(window)
    end
end

function _open_window(title::String, width::Int, height::Int, maximized::Bool, icon::Vector{Matrix{RGBA{N0f8}}},
                      headless::Bool, software::Bool,
                      frames_left::Int,
                      background::RGBA{Float32}, font::Font, validation::Bool,
                      device_extensions::Vector{String}, basic::Base.RefValue{VkPhysicalDeviceFeatures},
                      chain::Vector{_VkLink}, formats::Vector{Pair{VkFormat,UInt32}}, configure_device::F,
                      instance_extensions::Vector{String}, version::UInt32) where {F}
    platform = headless ? nothing : _platform()
    inbox = Inbox(width, height, headless)
    handle = C_NULL
    double_click = (DOUBLE_CLICK_TIME, DOUBLE_CLICK_DISTANCE)
    graphics = Graphics()
    window = nothing
    try
        if platform !== nothing
            created = _request(platform, :create; title, width, height, maximized, icon, inbox)
            handle = created.handle
            double_click = something(_desktop_double_click(platform.backend::Backend), created.double_click)
        end
        # The software renderer draws offscreen, also for a window on the
        # screen: its frames are copied there (see `_show_frame!`).
        swapchain = platform !== nothing && !software
        _create_instance!(graphics, title,
            union(swapchain ? platform.vulkan_extensions : String[], instance_extensions),
            validation, software, version)
        if swapchain && !isnull(graphics.instance)
            graphics.surface = _request(platform::Platform, :surface; handle, instance = graphics.instance,
                                        vk = graphics.vk::VulkanFunctions).surface
            pushfirst!(device_extensions, "VK_KHR_swapchain")
        end
        physical_device, family, seen = _find_device(graphics, software, device_extensions, formats)
        if isnull(physical_device) && swapchain
            # No GPU will do. Start over with the software renderer.
            _warn_software_fallback(seen)
            _release!(graphics)
            graphics = Graphics()
            software = true
            filter!(!=("VK_KHR_swapchain"), device_extensions)
            _create_instance!(graphics, title, instance_extensions, validation, software, version)
            physical_device, family, seen = _find_device(graphics, software, device_extensions, formats)
        end
        isnull(physical_device) && _no_device_error(software, seen)
        offscreen = isnull(graphics.surface)
        graphics.physical_device = physical_device
        if configure_device !== nothing
            _add_request!(device_extensions, basic, chain, formats,
                          configure_device(graphics.vk::VulkanFunctions, physical_device))
            lacking = _formats_missing(graphics, physical_device, formats)
            isempty(lacking) || throw(ArgumentError(
                "`configure_device` asked for formats that the graphics device does not have: " * join(lacking, ", ")))
        end
        graphics.formats = formats
        # Under the validation layer, a device with no more than that (see layers.jl).
        _limit_layer_formats!(getfield(graphics.instance, :handle), formats)
        # Drivers that implement Vulkan on top of another API (on macOS, over
        # Metal) require this extension to be enabled when they offer it.
        if "VK_KHR_portability_subset" in device_extension_names(graphics, physical_device) &&
           !("VK_KHR_portability_subset" in device_extensions)
            push!(device_extensions, "VK_KHR_portability_subset")
        end
        graphics.present_wait = !offscreen && _paced_by_driver((PLATFORM[]::Platform).backend::Backend) &&
                                _has_present_wait(graphics, physical_device)
        if graphics.present_wait
            for extension in PRESENT_WAIT_EXTENSIONS
                extension in device_extensions || push!(device_extensions, extension)
            end
        end
        device = graphics.device = _create_device(graphics, physical_device, family, device_extensions,
                                                  basic[], chain, graphics.present_wait)
        queue = graphics.queue = @vkout VkQueue vkGetDeviceQueue(graphics, device, family, 0)
        # A frame that is copied to a window is laid out as the window systems
        # take one: B G R and a byte they do not look at (see `_show_pixels!`).
        # A headless one is too, so that it is drawn as most windows are.
        color_format = !offscreen ? _pick_surface_format(graphics, physical_device, graphics.surface) :
                       VK_FORMAT_B8G8R8A8_SRGB
        depth_format = DEPTH_FORMAT
        _create_gui_objects!(graphics, family, color_format, depth_format)
        properties = @vkout VkPhysicalDeviceProperties vkGetPhysicalDeviceProperties(graphics, physical_device)

        window = Window(Event[], Event[], ButtonSet(), (NaN, NaN), true,
            _unpack_size(@atomic inbox.framebuffer), (@atomic inbox.scale), Int64(0), Int64(0), 0,
            background, Cursors.arrow, nothing,
            Gui(; font, double_click_time = double_click[1], double_click_distance = double_click[2]),
            graphics.instance, physical_device, device, queue, family,
            color_format, depth_format,
            inbox, handle, true,
            graphics, Int(properties.limits.maxImageDimension2D),
            nothing, nothing, nothing,
            true,
            false, Vertex[], Batch[], FrameImage[], UInt8[], Tuple{Int,Int}[], (0, 0),
            NTuple{4,Int32}[], frames_left, (NaN, NaN), headless, false, 0, false, false, nothing, nothing)
    finally
        if window === nothing
            # Opening failed part-way: undo what was done.
            _retire_inbox!(inbox)
            _release!(graphics)
            handle == C_NULL || _request(platform, :destroy; handle)
        end
    end
    @lock OPEN_WINDOWS_LOCK push!(OPEN_WINDOWS, window)
    # Every window starts with a request to be drawn. Some window systems do
    # not show a window, or send it anything, before its first frame, so an
    # application that waits for an event before drawing would wait forever.
    _start_events!(inbox)
    return window
end

@noinline function _warn_software_fallback(seen::Vector{String})
    message = "FrontPane: no graphics device has what FrontPane needs, so this window is drawn " *
              "on the CPU with the software renderer, which is much slower."
    Sys.isapple() && (message *= " On macOS, KosmicKrisp, the driver for Apple GPUs that comes with FrontPane, " *
                                 "needs Apple silicon and macOS 26 or later.")
    @warn message devices = join(seen, "; ")
    return
end

function _retire_inbox!(inbox::Inbox)
    lock(inbox.lock)
    try
        inbox.closed = true
        empty!(inbox.pending)
    finally
        unlock(inbox.lock)
    end
    return
end

"""
    isopen(window::Window) -> Bool

Whether `window` has not been closed with `close(window)` yet.
"""
Base.isopen(window::Window) = window.open

"""
    close(window::Window)

Close the window and release everything it holds, including its Vulkan
device. Closing a window twice is fine.

Vulkan objects that the application created from `window.device` must be
destroyed before this, while the device still exists. `close` first waits for
the GPU to finish what it is doing.
"""
function Base.close(window::Window)
    window.open || return nothing
    # The system's file dialog goes with the window, while the window is
    # still one that can ask for that.
    _close_system_dialog!(window)
    window.open = false
    window.drawing = false
    window.pending = 0          # a frame being recorded is over
    @lock OPEN_WINDOWS_LOCK delete!(OPEN_WINDOWS, window)
    _retire_inbox!(window.inbox)
    graphics = window.graphics
    try
        isnull(graphics.device) || vkDeviceWaitIdle(graphics, graphics.device)
        window.target === nothing || _destroy(graphics, window.target)
        window.target = nothing
        window.texture === nothing || _destroy(window.texture)
        window.texture = nothing
        window.image_texture === nothing || _destroy(window.image_texture)
        window.image_texture = nothing
        _release!(graphics)
    finally
        if window.handle != C_NULL
            platform = PLATFORM[]
            if platform !== nothing && (@atomic platform.state) === :running
                _request(platform, :destroy; handle = window.handle)
            end
        end
        # A task waiting in `wait_events!` finds the window closed.
        _wake(window.inbox)
    end
    return nothing
end

_check_open(window::Window) =
    window.open || throw(ArgumentError("the window has been closed"))

# ---------------------------------------------------------------------------
# Events.

# Move what has arrived into `window.events` and bring the window's input
# state up to date with the newest of it.
function _take_events!(window::Window)
    events = window.events
    before = length(events)
    _drain!(events, window.inbox)
    # Motion that does not fit whether the mouse is locked happened before the
    # lock, or its release, took effect: positions just after the application
    # locked the mouse, or amounts just after it let go. Neither is wanted.
    locked = window.mouse_locked
    index = before + 1
    while index <= length(events)
        event = events[index]
        if event.tag === EventTags.motion && event.locked != locked
            deleteat!(events, index)
        else
            index += 1
        end
    end
    if length(events) > before
        newest = last(events)
        window.buttons = newest.buttons
        window.mouse = newest.mouse
        window.visible = newest.visible
        window.focused = newest.focused
    end
    return
end

"""
    poll_events!(window) -> window.events

Append the events that have arrived since the last call to the end of
`window.events`, without waiting, and return that queue.

This also updates `window.buttons` and `window.mouse` to the state after the
newest event, for code that only needs to know where things stand now.

Events stay in `window.events` until you remove them, or until
[`begin_drawing!`](@ref), which polls too, moves them to `window.frame_events`.
An application that draws frames need not poll or empty the queue itself,
and should not empty it: the widgets only see the events that
`begin_drawing!` takes.
"""
function poll_events!(window::Window)
    if window.open
        window.handle == C_NULL || _pump_inline(window.inbox)
        _take_events!(window)
    end
    return window.events
end

# A timer that wakes whoever waits on `inbox` when it fires, unless it is
# closed first. A task of our own rather than `Timer(callback, delay)`: that
# one reports a failing callback by printing to `stderr`, a dynamic call that
# a trimmed program (`juliac --trim`) cannot make.
_wake_after(inbox::Inbox, seconds::Real) = _notify_after(inbox.wake, seconds)

function _notify_after(waker::Waker, seconds::Real)
    timer = Timer(max(seconds, 0.001))
    Threads.@spawn begin
        fired = try
            wait(timer)
            true
        catch
            false       # closed before it fired
        end
        fired && _notify!(waker)
        nothing
    end
    return timer
end

"""
    wait_events!(window, deadline = typemax(Int64)) -> window.events

Like [`poll_events!`](@ref), but if `window.events` would be empty, first wait
until an event arrives or until the window's clock reaches `deadline`, in
nanoseconds (see [`Window`](@ref)). For a timeout from the current frame, use
`wait_events!(window, window.time + timeout)`.

While waiting, the task yields, so other Julia tasks keep running. Returns at
once if the window is closed or [`should_close`](@ref) is `true`. To wait a
while before taking in what has arrived, call [`sleep_until`](@ref) first.
"""
function wait_events!(window::Window, deadline::Integer = typemax(Int64))
    while window.open
        window.handle == C_NULL || _pump_inline(window.inbox)
        _take_events!(window)
        isempty(window.events) || break
        _wait_once(window, Int64(deadline)) || break
    end
    return window.events
end

"""
    sleep_until(window, deadline)

Wait until the window's clock reaches `deadline`, in nanoseconds (see
[`Window`](@ref)), whatever happens meanwhile. Events that arrive are kept for
the next [`poll_events!`](@ref) or [`wait_events!`](@ref). For example, to
draw at most 60 frames a second, and only when there is input:

```julia
sleep_until(window, window.time + 16_666_667)
wait_events!(window)
```

While waiting, the task yields, so other Julia tasks keep running. Returns at
once if the window is closed or [`should_close`](@ref) is `true`.
"""
function sleep_until(window::Window, deadline::Integer)
    while window.open
        window.handle == C_NULL || _pump_inline(window.inbox)
        _wait_once(window, Int64(deadline)) || break
    end
    return
end

# Wait until something wakes the window (an event, fed time, closing), or its
# clock reaches `deadline`. Returns `false` at once, without waiting, if it
# already has, or if the window should close.
function _wait_once(window::Window, deadline::Int64)
    inbox = window.inbox
    now = _clock(inbox)
    (now >= deadline || should_close(window)) && return false
    timer = nothing
    # A headless window's clock only moves when time is fed, which wakes it.
    if !inbox.headless
        real_now = time_ns()
        real_deadline = deadline == typemax(Int64) ? typemax(UInt64) : real_now + UInt64(deadline - now)
        limit = min(real_deadline, _wait_limit(real_now))
        if limit != typemax(UInt64)
            timer = _wake_after(inbox, (max(limit, real_now) - real_now) / 1e9)
        end
    end
    try
        # Also woken when another task closes the window.
        _wait!(inbox.wake)
    finally
        timer === nothing || close(timer)
    end
    return true
end

"""
    should_close(window) -> Bool

Whether the user has asked for `window` to be closed.

This becomes `true` at the moment the request arrives, before the `EventTags.close`
event has been polled, and stays `true`, so an application loop can simply be
`while !should_close(window)`. Nothing closes by itself: leave the loop and
call `close(window)`.

The flag is atomic. It may be read, and set with [`should_close!`](@ref),
from any task or thread while the window is in use.
"""
should_close(window::Window) = @atomic window.inbox.should_close

"""
    should_close!(window, value::Bool)

Set the flag that [`should_close`](@ref) returns. Use `true` to make the
application's own loop end, for example when a Quit button is pressed, and
`false` to decline a request from the user, for example after asking about
unsaved changes.
"""
function should_close!(window::Window, value::Bool)
    @atomic window.inbox.should_close = value
    value && _wake(window.inbox)           # a task waiting for the window stops
    return
end

"""
    feed_button!(window, button::Button, pressed::Bool; repeat = false)

Deliver a `EventTags.button` event to `window` as if the user had pressed
(`pressed = true`) or released `button`. With `repeat = true` the press is
marked as an automatic repeat of a key that is being held down. The event shows up in `window.events` after the
next [`poll_events!`](@ref) or [`wait_events!`](@ref), exactly like a real one.

This is how tests and precompile workloads drive a headless window, but it
works on any window, and may be called from any task or thread.
"""
function feed_button!(window::Window, button::Button, pressed::Bool; repeat::Bool = false)
    button === Buttons.none && throw(ArgumentError("`Buttons.none` cannot be pressed or released"))
    repeat && !pressed && throw(ArgumentError("only a press can be a repeat"))
    _post!(window.inbox, EventTags.button; button = Int(button), pressed, repeat)
    return nothing
end

"""
    feed_key!(window, key::Button; holding = ())

Feed a press and release of `key`, as [`feed_button!`](@ref) twice would.
`holding` is a key, or a tuple of keys, held down around it, for shortcuts:

```julia
feed_key!(window, Buttons.key_a; holding = Buttons.key_left_control)    # Ctrl+A
```
"""
function feed_key!(window::Window, key::Button; holding::Union{Button,Tuple{Vararg{Button}}} = ())
    held = holding isa Button ? (holding,) : holding
    foreach(button -> feed_button!(window, button, true), held)
    feed_button!(window, key, true)
    feed_button!(window, key, false)
    foreach(button -> feed_button!(window, button, false), reverse(held))
    return nothing
end

"""
    feed_mouse_position!(window, x, y)

Deliver an `EventTags.motion` event to `window`, as if the user had moved the
mouse to `(x, y)` in pixels. Pass `NaN, NaN` for the mouse leaving the window.
May be called from any task or thread. See also [`feed_button!`](@ref) and
[`feed_locked_motion!`](@ref).
"""
function feed_mouse_position!(window::Window, x::Real, y::Real)
    _post!(window.inbox, EventTags.motion; x, y)
    return nothing
end

"""
    feed_text!(window, text)

Deliver an `EventTags.text` event to `window`, as if the user had entered
`text`. May be called from any task or thread. See also [`feed_button!`](@ref).
"""
function feed_text!(window::Window, text::String)
    isempty(text) || _post!(window.inbox, EventTags.text; text = String(text))
    return nothing
end

"""
    feed_composition!(window, text)

Deliver an `EventTags.composition` event to `window`, as if an input method
were composing `text`; an empty `text` ends the composing. May be called from
any task or thread. See also [`feed_button!`](@ref).
"""
function feed_composition!(window::Window, text::String)
    _post!(window.inbox, EventTags.composition; text)
    return nothing
end

"""
    feed_scroll!(window, scroll_x, scroll_y)

Deliver an `EventTags.scroll` event to `window`, as if the user had scrolled by
that amount; one notch of a mouse wheel is 1.0. May be called from any task or
thread. See also [`feed_button!`](@ref).
"""
function feed_scroll!(window::Window, scroll_x::Real, scroll_y::Real)
    _post!(window.inbox, EventTags.scroll; x = scroll_x, y = scroll_y)
    return nothing
end

"""
    feed_drag!(window, x, y; text = false, paths = false)

Deliver what a drag from another program over `window` would: something that
offers `text`, files and folders (`paths`), or both, is at `(x, y)` in
pixels. The window gets an `EventTags.drag` event whose `target` is the drop
target there that would take it (see [`drop_target!`](@ref)), unless the drag
was there already. End it with [`feed_drag_end!`](@ref) or
[`feed_drop!`](@ref). May be called from any task or thread.
"""
function feed_drag!(window::Window, x::Real, y::Real; text::Bool = false, paths::Bool = false)
    _drag_over!(window.inbox, x, y, paths, text)
    return nothing
end

"""
    feed_drag_end!(window)

Deliver what the end of a drag from another program would, as when it leaves
the window or is given up: an `EventTags.drag_end` event, if there was a drag
(see [`feed_drag!`](@ref)). May be called from any task or thread.
"""
function feed_drag_end!(window::Window)
    _drag_end!(window.inbox)
    return nothing
end

"""
    feed_drop!(window, paths::Vector{String}, x, y)
    feed_drop!(window, text::String, x, y)

Deliver what a drop would: the user drags the files or folders `paths`, or
`text`, from another program to `(x, y)` in pixels and lets go. As with a
real drop, the drop target there (see [`drop_target!`](@ref)) decides what
the window gets: an `EventTags.drop_paths` or `EventTags.drop_text` event,
with files as text for a target that takes only text, or nothing, if no
target there takes it or `paths` is empty. Before it comes an
`EventTags.drag` event, unless the drag was there already, and after it the
`EventTags.drag_end` event. The drop target gets it in the next frame. May
be called from any task or thread. To drop on a drop target by its ID,
wherever it is, see [`feed_drop!(window, paths_or_text, id)`](@ref feed_drop!).

```julia
feed_drop!(window, ["/home/me/notes.txt"], 40, 60)
begin_drawing!(window)
target = drop_target!(window, ID(FILES, 1), area; paths = true)
target.drops[1].paths == ["/home/me/notes.txt"]     # if (40, 60) was in `area` in the last frame
```
"""
function feed_drop!(window::Window, paths::Vector{String}, x::Real, y::Real)
    _drop!(window.inbox, x, y, true, false, () -> _dropped_files(copy(paths)), () -> nothing)
    return nothing
end

function feed_drop!(window::Window, text::String, x::Real, y::Real)
    _drop!(window.inbox, x, y, false, true, () -> nothing, () -> text)
    return nothing
end

"""
    feed_visible!(window, visible::Bool)

Deliver a `EventTags.visibility` event to `window`, as if it had been minimized
or brought back. Nothing is delivered if that is the state it is in already.
May be called from any task or thread. See also [`feed_button!`](@ref).
"""
function feed_visible!(window::Window, visible::Bool)
    _post!(window.inbox, EventTags.visibility; state = visible)
    return nothing
end

"""
    feed_frame_info!(window, info::FrameInfo)

Deliver an `EventTags.frame_info` event to `window`, as if the window system
had said when a frame was presented; see [`request_frame_info!`](@ref).
May be called from any task or thread. See also [`feed_button!`](@ref).
"""
function feed_frame_info!(window::Window, info::FrameInfo)
    _post!(window.inbox, EventTags.frame_info; frame_info = info)
    return nothing
end

"""
    feed_close!(window)

Deliver a `EventTags.close` event to `window` and set [`should_close`](@ref), as if the
user had asked to close it.
May be called from any task or thread. See also [`feed_button!`](@ref).
"""
function feed_close!(window::Window)
    _post!(window.inbox, EventTags.close)
    return nothing
end

"""
    feed_locked_motion!(window, dx, dy)

Deliver an `EventTags.motion` event with the mouse moved by `(dx, dy)`, as
the mouse does while it is locked (see [`lock_mouse!`](@ref)). It is ignored
while the mouse is not locked, as such motion would be. May be called from any
task or thread. See also [`feed_mouse_position!`](@ref).
"""
function feed_locked_motion!(window::Window, dx::Real, dy::Real)
    _post!(window.inbox, EventTags.motion; x = dx, y = dy, relative = true)
    return nothing
end

"""
    feed_focus!(window, focused::Bool)

Deliver an `EventTags.focus` event to `window`, as if it had got the keyboard
(`focused = true`) or another window had taken it. A headless window then does
what a window system does with a locked mouse (see [`lock_mouse!`](@ref)):
lets go of it when the window loses the keyboard, and locks it again when the
window gets it back. Has no effect if `focused` is already the state.
"""
function feed_focus!(window::Window, focused::Bool)
    inbox = window.inbox
    headless = window.handle == C_NULL
    headless && !focused && _set_locked!(inbox, false)
    _post!(inbox, EventTags.focus; state = focused)
    headless && focused && _set_locked!(inbox, first(_lock_request(inbox)))
    return nothing
end

"""
    feed_time!(window, nanoseconds)

Let `nanoseconds` pass on the clock of a headless window, which otherwise
stands still (see [`Window`](@ref)). Events fed afterwards carry the new time,
the next [`begin_drawing!`](@ref) sets `window.time` and `window.dt` from it,
and a task waiting in [`wait_events!`](@ref) or [`sleep_until`](@ref) whose
deadline is reached stops waiting.
May be called from any task or thread. See also [`feed_button!`](@ref).
"""
function feed_time!(window::Window, nanoseconds::Integer)
    inbox = window.inbox
    inbox.headless || throw(ArgumentError(
        "only a headless window's clock can be fed; an on-screen window's clock is real time"))
    nanoseconds >= 0 || throw(ArgumentError("time can only be fed forward, got $nanoseconds nanoseconds"))
    @atomic inbox.fed += Int64(nanoseconds)
    _wake(inbox)
    return nothing
end

# ---------------------------------------------------------------------------
# What the application asks of the OS window. These return at once; the
# window system is told shortly afterwards, on its own thread.

function _post_requests!(window::Window)
    inbox = window.inbox
    caret = window.text_input
    lock(inbox.lock)
    inbox.cursor = window.cursor
    inbox.text_input = caret !== nothing
    caret === nothing ||
        (inbox.text_caret = (caret.x, caret.y, caret.width, caret.height))
    unlock(inbox.lock)
    @atomic inbox.requests_pending = true
    window.handle == C_NULL || _wake_platform()
    return
end

"""
    lock_mouse!(window, locked::Bool)

Lock the mouse to the window, or let it go. While it is locked, the pointer is
hidden and stays where it is, and moving the mouse reports how far it moved
instead of where it is: `event.locked_motion` on motion events, and
[`locked_motion`](@ref) for a frame. This is what a first-person camera needs,
since a pointer would stop at the edge of the screen.

Starting with the next events taken in, every motion event is of the new
kind. On release, the pointer is back where it was when the mouse was locked,
which is where `window.mouse` says it is.

The lock stays until it is released here, also when another window takes the
keyboard: then the window system lets go of the mouse, and when the window has
the keyboard again, it is locked again. The click that brings the window back
is not reported; an `EventTags.focus` event is. While locked, the widgets take
no input at all, neither the mouse nor the keyboard (not even Tab), and every
button is the application's.

```julia
begin_drawing!(window)
pressed(window, Buttons.key_e) && lock_mouse!(window, !window.mouse_locked)
dx, dy = locked_motion(window)
```

A headless window is locked at once while it has the keyboard; see
[`feed_locked_motion!`](@ref) and [`feed_focus!`](@ref).
"""
function lock_mouse!(window::Window, locked::Bool)
    _check_open(window)
    locked == window.mouse_locked && return
    window.mouse_locked = locked
    inbox = window.inbox
    lock(inbox.lock)
    inbox.want_lock = locked
    if locked
        # The mouse stays where the application knows it to be, or in the
        # middle if it is not over the window.
        x, y = window.mouse
        inbox.lock_at = isnan(x) || isnan(y) ? (window.size[1] / 2, window.size[2] / 2) :
                        (x, y)
    end
    focused = inbox.focused
    unlock(inbox.lock)
    if window.handle == C_NULL
        _set_locked!(inbox, locked && focused)          # no window system to wait for
    else
        @atomic inbox.requests_pending = true
        _wake_platform()
    end
    return
end

"""
    set_cursor!(window, cursor::Cursor)

Set the shape of the mouse pointer while it is over `window`, for example
`Cursors.text` over a text field and `Cursors.hand` over a button. The shape
stays until it is set again; `Cursors.arrow` is the normal pointer.

It is cheap to call this every frame with the shape that fits what the mouse
is over: nothing happens unless the shape actually changes.

Widgets set the pointer too, to the shape that fits the one the mouse is
over. When this is called while a frame is being drawn, it says what the
pointer should be in that frame wherever no widget has a say, and takes
effect when the frame is done.
"""
function set_cursor!(window::Window, cursor::Cursor)
    _check_open(window)
    if window.drawing
        window.gui.requested_cursor = cursor
    else
        _apply_cursor!(window, cursor)
    end
    return
end

function _apply_cursor!(window::Window, cursor::Cursor)
    if window.cursor !== cursor
        window.cursor = cursor
        _post_requests!(window)
    end
    return
end

"""
    start_text_input!(window, caret::PixelRect)

Tell the operating system that the user is entering text in `window`, and
that the caret (the text cursor) is at `caret`, in pixels. Call it when a text
field gains focus and again whenever the caret moves; calling it every frame
is fine, nothing happens unless something changed. End with
[`stop_text_input!`](@ref).

This is for input methods, which people use to enter Chinese, Japanese,
Korean and other languages: they show a list of candidates, and on most
systems also the text being composed, in a small window of their own that
belongs next to the caret. The result still arrives as `EventTags.text` events.
On Wayland the text being composed is the application's to show: it arrives
as `EventTags.composition` events (see [`Event`](@ref)), which
[`text_field!`](@ref) handles.

!!! note
    Text events are delivered whether or not this has been called. Whether the
    input method can be told where the caret is depends on the window system
    and on the input method: on X11, those that position their own composition
    window are told; on Windows, the system's input method is; on macOS,
    the input method asks, and is given it. On Wayland the input method is
    told, and it is only in use between this and [`stop_text_input!`](@ref):
    otherwise keys arrive as they are pressed.
"""
function start_text_input!(window::Window, caret::PixelRect)
    _check_open(window)
    if window.text_input != caret
        window.text_input = caret
        _post_requests!(window)
    end
    return
end

"""
    stop_text_input!(window)

Tell the operating system that text is no longer being entered in `window`.
See [`start_text_input!`](@ref).
"""
function stop_text_input!(window::Window)
    _check_open(window)
    if window.text_input !== nothing
        window.text_input = nothing
        _post_requests!(window)
    end
    return
end

# A headless window has no operating system to share a clipboard with; these
# windows share one among themselves, so that tests can copy and paste.
const HEADLESS_CLIPBOARD = Ref("")
const HEADLESS_CLIPBOARD_PATHS = Ref(String[])      # guarded by `HEADLESS_CLIPBOARD_LOCK` too
const HEADLESS_CLIPBOARD_LOCK = ReentrantLock()

"""
    get_clipboard(window) -> String

The text on the operating system's clipboard, or `""` if the clipboard is
empty or holds something that is not text. Files on the clipboard, as a file
manager puts them there, usually come with their paths as text; for the files
themselves see [`get_clipboard_paths`](@ref).

Headless windows do not touch the real clipboard: they share a separate one
of their own.
"""
function get_clipboard(window::Window)
    _check_open(window)
    window.handle == C_NULL && return @lock HEADLESS_CLIPBOARD_LOCK HEADLESS_CLIPBOARD[]
    return _request(_platform(), :get_clipboard).text
end

"""
    set_clipboard!(window, text)

Put `text` on the operating system's clipboard, replacing what was there.
See also [`get_clipboard`](@ref).
"""
function set_clipboard!(window::Window, text::String)
    _check_open(window)
    # The clipboard takes C strings, which end at the first NUL character.
    text = replace(String(text), '\0' => "")
    if window.handle == C_NULL
        @lock HEADLESS_CLIPBOARD_LOCK (HEADLESS_CLIPBOARD[] = text; HEADLESS_CLIPBOARD_PATHS[] = String[])
    else
        _request(_platform(), :set_clipboard; title = text)
    end
    return
end

"""
    get_clipboard_paths(window) -> Vector{String}

The absolute paths of the files and folders on the operating system's
clipboard, as when they were copied in a file manager; empty if the clipboard
holds none. Only local files are listed. The vector is yours to change.

Headless windows do not touch the real clipboard: they share a separate one
of their own. See also [`set_clipboard_paths!`](@ref) and, for dropped files,
[`drop_target!`](@ref).
"""
function get_clipboard_paths(window::Window)
    _check_open(window)
    window.handle == C_NULL && return @lock HEADLESS_CLIPBOARD_LOCK copy(HEADLESS_CLIPBOARD_PATHS[])
    return copy(_request(_platform(), :get_clipboard_paths).paths)
end

"""
    set_clipboard_paths!(window, paths)

Put the files and folders `paths` on the operating system's clipboard,
replacing what was there, as copying them in a file manager does: pasting in
one then copies them there. Relative paths are taken from the current
directory. The files are not looked at, and need not exist.

The paths also go on the clipboard as text, one per line, for programs that
only take text, so [`get_clipboard`](@ref) then returns that. With no paths,
the clipboard is left empty. A path with a NUL character in it is an
`ArgumentError`.
"""
function set_clipboard_paths!(window::Window, paths::AbstractVector{<:AbstractString})
    _check_open(window)
    absolute = String[abspath(path) for path in paths]
    any(path -> '\0' in path, absolute) && throw(ArgumentError("a path cannot have a NUL character in it"))
    isempty(absolute) && (set_clipboard!(window, ""); return)
    # Not as text if that would not be text: a path need not be UTF-8.
    text = something(_lines_as_text(absolute), "")
    if window.handle == C_NULL
        @lock HEADLESS_CLIPBOARD_LOCK (HEADLESS_CLIPBOARD[] = text; HEADLESS_CLIPBOARD_PATHS[] = absolute)
    else
        _request(_platform(), :set_clipboard_paths; title = text, paths = absolute)
    end
    return
end

# ---------------------------------------------------------------------------
# The system's file dialog, for `open_file_dialog!` (see "File dialogs" in
# platform.jl). A window has at most one, `window.gui.file_dialog`.

# Show the system's file dialog for the file dialog `target`, closing the one
# the window had. Its answer comes as an `EventTags.file_dialog` event. A
# headless window has no dialog to show, but waits for an answer all the
# same, which `feed_file_dialog!` gives.
function _open_system_dialog!(window::Window, target::ID, options::FileDialogOptions)
    _close_system_dialog!(window)
    inbox = window.inbox
    serial = Threads.atomic_add!(FILE_DIALOG_COUNT, UInt64(1)) + 1
    dialog = FileDialog(inbox, serial, options)
    lock(inbox.lock)
    try
        inbox.file_dialog, inbox.file_dialog_target = serial, target
    finally
        unlock(inbox.lock)
    end
    window.gui.file_dialog = dialog
    if window.handle != C_NULL
        platform = _platform()
        backend = platform.backend
        backend === nothing || _open_system_dialog!(backend, platform, window.handle, dialog)
    end
    return
end

# Close the system's file dialog of the window, if it has one. Its answer is
# no longer waited for first, so that none comes after this. The backend is
# told even if the dialog was answered: an answer that was fed leaves the
# real dialog open.
function _close_system_dialog!(window::Window)
    dialog = window.gui.file_dialog
    dialog === nothing && return
    window.gui.file_dialog = nothing
    inbox = window.inbox
    lock(inbox.lock)
    try
        inbox.file_dialog == dialog.serial && (inbox.file_dialog = 0)
    finally
        unlock(inbox.lock)
    end
    if window.handle != C_NULL
        platform = PLATFORM[]
        if platform !== nothing && (@atomic platform.state) === :running
            backend = platform.backend
            backend === nothing || _close_system_dialog!(backend, platform, dialog)
        end
    end
    return
end

"""
    feed_file_dialog!(window, paths::Vector{String})
    feed_file_dialog!(window, path::String)
    feed_file_dialog!(window, nothing)

Answer the system's file dialog that an open [`open_file_dialog!`](@ref)
or [`file_picker!`](@ref) of `window` waits for, as a user would in that
dialog: by choosing `paths` (or the one `path`) in it, or, with `nothing` or
no paths, by closing it without choosing. The window gets the
`EventTags.file_dialog` event that a real dialog's answer is, and the file
dialog returns it in the next frame, as it is: like a real dialog's, the
answer is not checked against what was asked for. Relative paths are taken
from the current directory.

A headless window has no dialog on any screen, but its file dialogs wait for
one's answer all the same, so this is how a test, or a program with no
screen, plays the dialog's part:

```julia
picked = open_file_dialog!(window, ID(FILES, 1))     # a frame: it opens
...
feed_file_dialog!(window, "/home/me/notes.txt")
begin_drawing!(window)
picked = open_file_dialog!(window, ID(FILES, 1))
picked.chosen && picked.paths == ["/home/me/notes.txt"]
```

On a window on the screen, the real dialog is closed once the answer is
taken. Throws an `ArgumentError` if no file dialog of the window waits for
the system's: none is open, or its answer came already. To make one return
something without going through the system's dialog, see
[`use_file_dialog!`](@ref) and [`use_file_picker!`](@ref).
"""
function feed_file_dialog!(window::Window, paths::Vector{String})
    _check_open(window)
    inbox = window.inbox
    lock(inbox.lock)
    serial = try
        inbox.file_dialog
    finally
        unlock(inbox.lock)
    end
    (serial != 0 && _answer_file_dialog!(inbox, serial, String[abspath(path) for path in paths])) ||
        throw(ArgumentError("no file dialog of the window is waiting for the system dialog's answer"))
    return nothing
end

feed_file_dialog!(window::Window, path::String) = feed_file_dialog!(window, String[path])
feed_file_dialog!(window::Window, ::Nothing) = feed_file_dialog!(window, String[])

# ---------------------------------------------------------------------------
# Drawing.

"""
    begin_drawing!(window)

Start a new frame. Any frame that was started and not finished with
[`end_drawing!`](@ref) or [`submit_commands!`](@ref) is discarded.

It polls, and moves everything in `window.events` to `window.frame_events`,
which then holds this frame's events and nothing else, leaving `window.events`
empty. The widgets react to this frame's input, and [`pressed`](@ref),
[`scrolled`](@ref) and [`dragged`](@ref) give the application what they leave.

This also updates `window.size`, `window.scale`, `window.time`, `window.dt` and
`window.frame`, which then stay constant until the next `begin_drawing!`, so a
whole frame is laid out for one size, and animated for one moment, even if the
user is resizing the window meanwhile. The window's texture carries over from
earlier frames.
"""
function begin_drawing!(window::Window)
    _check_open(window)
    window.pending == 0 || _abandon_frame!(window)
    window.handle == C_NULL || _pump_inline(window.inbox)
    _take_events!(window)
    frame = window.frame_events
    isempty(frame) || (window.frame_start_mouse = last(frame).mouse)
    append!(empty!(frame), window.events)
    empty!(window.events)
    empty!(window.vertices)
    empty!(window.batches)
    empty!(window.clips)
    empty!(window.frame_images)
    empty!(window.image_bytes)
    window.size = _unpack_size(@atomic window.inbox.framebuffer)
    window.scale = @atomic window.inbox.scale
    now = _clock(window.inbox)
    window.dt, window.time = now - window.time, now
    window.frame += 1
    window.wants_frame_info = false
    window.drawing = true
    _begin_gui_frame!(window)
    return
end

_check_drawing(window::Window) = window.drawing || throw(ArgumentError(
    "this must be called between `begin_drawing!` and `end_drawing!`"))

"""
    request_frame_info!(window) -> Bool

Ask, before [`end_drawing!`](@ref) or [`begin_commands!`](@ref), for an
`EventTags.frame_info` event that tells when this frame was presented. A frame
that is dropped gets none. Returns `false`, and there will be no event, if the
window system cannot tell: only Wayland can. A headless window's events come
from [`feed_frame_info!`](@ref).

The event ends [`wait_events!`](@ref) like any other: a loop that draws after
each event, and asks for every frame, never rests.
"""
function request_frame_info!(window::Window)
    _check_open(window)
    _check_drawing(window)
    window.wants_frame_info = window.inbox.headless || _can_request_frame_info()
    return window.wants_frame_info
end

"""
    add_to_atlas!(window, image::AbstractMatrix{RGBA{N0f8}}) -> PixelRect

Add `image` to the window's atlas and return where it was put, as a
[`PixelRect`](@ref) in texels. Use that rectangle for the texture coordinates of
the vertices that draw it: `rect.x`, `rect.y` is the top-left corner of
`image[1, 1]` and `rect.x + rect.width`, `rect.y + rect.height` the
bottom-right corner of the image.

The atlas is a texture that the window manages itself and that also holds
the glyphs of its text, so images added here can be drawn in the same frame
as text and as each other. The image stays in the atlas until
[`clear_atlas!`](@ref) empties it: add each image once and keep its rectangle,
rather than adding it again every frame. The atlas is $ATLAS_WIDTH texels wide, so an image can be at
most $(ATLAS_WIDTH - 3) texels wide; it grows downward as needed.

`image` is indexed `image[row, column]` with `image[1, 1]` at the top-left.
Its colors have their alpha multiplied in, in linear light, and are then
sRGB-encoded, as [`GlyphBitmaps`](@ref) has them: half-transparent full red
is `RGBA{N0f8}(0.737, 0, 0, 0.5)`, not `(0.5, 0, 0, 0.5)`. White with alpha
`c` in all of the image is a mask, which the vertex color colors. The
image is copied, so it may be modified afterwards without affecting what is
drawn.

The texel is multiplied by the vertex color. Sampling is bilinear.
Coordinates on or just outside the edge of the rectangle read the image's own
edge texels, as if it were a texture of its own that clamps at its edges.

Shapes in a plain color need no image: the atlas is opaque white at texture
coordinates `(0, 0)`.
"""
function add_to_atlas!(window::Window, image::AbstractMatrix{RGBA{N0f8}})
    _check_open(window)
    height, width = size(image)
    (width > 0 && height > 0) || throw(ArgumentError("the texture image must not be empty"))
    width + 3 <= ATLAS_WIDTH || throw(ArgumentError(
        "the texture image is $width texels wide; the limit is $(ATLAS_WIDTH - 3)"))
    atlas = window.gui.atlas
    # One extra texel all around, filled with a copy of the nearest edge.
    x0, y0 = _allocate!(atlas, width + 2, height + 2)
    pixels = atlas.pixels
    rows, columns = axes(image)
    for row in 0:height + 1, column in 0:width + 1
        pixels[x0 + column + 1, y0 + row + 1] = image[rows[clamp(row, 1, height)], columns[clamp(column, 1, width)]]
    end
    _filled!(atlas, x0, y0, height + 2)
    return PixelRect(x0 + 1, y0 + 1, width, height)
end

"""
    clear_atlas!(window)

Empty the window's texture, the atlas that holds the glyphs of its text, the
shapes its widgets are drawn with, and the images given to
[`add_to_atlas!`](@ref), and shrink it back to its starting size.

The atlas only grows: every glyph at every size that has been drawn stays in
it, up to a limit. An application that has drawn text at many sizes, or in
many fonts, that it will not draw again can call this to start afresh.
Glyphs and shapes are rendered again the next time they are drawn, but the
rectangles that `add_to_atlas!` returned are no longer valid: add those
images again.

This must not be called between `begin_drawing!` and `end_drawing!`, since
what is already drawn in the frame refers to the atlas as it was.
"""
function clear_atlas!(window::Window)
    _check_open(window)
    window.drawing && throw(ArgumentError(
        "`clear_atlas!` must not be called between `begin_drawing!` and `end_drawing!`"))
    _reset!(window.gui.atlas)
    return nothing
end

function _current_clip(window::Window)
    isempty(window.clips) || return last(window.clips)
    return (Int32(0), Int32(0), Int32(window.size[1]), Int32(window.size[2]))
end

"""
    push_clip!(window, rect::PixelRect)

Restrict drawing to `rect` until the matching [`pop_clip!`](@ref). Clips nest:
the area drawn to is the intersection of every clip that is currently pushed,
in the current overlay (see [`push_overlay!`](@ref)), which starts with none.
The edges of `rect` are rounded to whole pixels.
"""
function push_clip!(window::Window, rect::PixelRect)
    _check_drawing(window)
    x, y, width, height = _current_clip(window)
    edge(value, low, high) = isnan(value) ? low : Int32(clamp(round(value), low, high))
    x0 = edge(rect.x, x, x + width)
    y0 = edge(rect.y, y, y + height)
    x1 = edge(rect.x + rect.width, x0, x + width)
    y1 = edge(rect.y + rect.height, y0, y + height)
    push!(window.clips, (x0, y0, x1 - x0, y1 - y0))
    return
end

"""
    pop_clip!(window)

Undo the most recent [`push_clip!`](@ref).
"""
function pop_clip!(window::Window)
    _check_drawing(window)
    isempty(window.clips) && throw(ArgumentError("`pop_clip!` without a matching `push_clip!`"))
    pop!(window.clips)
    return
end

# Extend the last batch or start a new one for `count` vertices about to be
# appended. Returns false if the current clip is empty and nothing should be
# drawn.
function _reserve_batch!(window::Window, count::Int; texture::Int32 = ATLAS_TEXTURE,
                         sampler::Int32 = Int32(SAMPLER_LINEAR), mode::Int32 = PREMULTIPLIED_MODE)
    scissor = _current_clip(window)
    (scissor[3] > 0 && scissor[4] > 0) || return false
    batches = window.batches
    batch = isempty(batches) ? nothing : last(batches)
    layer = last(window.gui.layer_stack)
    if batch !== nothing && (batch.scissor, batch.texture, batch.sampler, batch.mode, batch.layer) ==
                            (scissor, texture, sampler, mode, layer)
        batches[end] = Batch(scissor, batch.first, batch.count + count, texture, sampler, mode, layer)
    else
        push!(batches, Batch(scissor, length(window.vertices), count, texture, sampler, mode, layer))
    end
    return true
end

"""
    draw_tri!(window, a::Vertex, b::Vertex, c::Vertex)
    draw_tri!(window, vertices)

Draw a triangle, or one triangle for every three consecutive elements of
`vertices` (a tuple or vector of [`Vertex`](@ref)).

Triangles are drawn in the order they are submitted, later ones over earlier
ones, on top of the 3D scene if there is one; what is drawn in an overlay (see
[`push_overlay!`](@ref)) goes over the rest. Either winding order is drawn.
Colors are blended in linear light and interpolated across the triangle.
"""
function draw_tri!(window::Window, a::Vertex, b::Vertex, c::Vertex)
    _check_drawing(window)
    _reserve_batch!(window, 3) && push!(window.vertices, a, b, c)
    return
end

draw_tri!(window::Window, vertices::NTuple{3,Vertex}) = draw_tri!(window, vertices...)

function draw_tri!(window::Window, vertices::Union{AbstractVector{Vertex},Tuple{Vararg{Vertex}}})
    _check_drawing(window)
    length(vertices) % 3 == 0 || throw(ArgumentError(
        "the number of vertices must be a multiple of 3, got $(length(vertices))"))
    isempty(vertices) && return
    _reserve_batch!(window, length(vertices)) && append!(window.vertices, vertices)
    return
end

_channel(x::Real) = isnan(x) ? 0x00 : round(UInt8, 255 * clamp(Float32(x), 0.0f0, 1.0f0))

# Append the pixels of `image` to `bytes` as RGBA, one byte each, row after row.
function _append_rgba!(bytes::Vector{UInt8}, image::AbstractMatrix{<:Colorant})
    height, width = size(image)
    index = length(bytes)
    resize!(bytes, index + 4 * width * height)
    for row in axes(image, 1), column in axes(image, 2)
        color = convert(RGBA{Float32}, image[row, column])
        bytes[index + 1] = _channel(color.r)
        bytes[index + 2] = _channel(color.g)
        bytes[index + 3] = _channel(color.b)
        bytes[index + 4] = _channel(color.alpha)
        index += 4
    end
    return
end

# The usual image type has the bytes already; they only need to be put in rows.
function _append_rgba!(bytes::Vector{UInt8}, image::Matrix{RGBA{N0f8}})
    height, width = size(image)
    index = length(bytes)
    resize!(bytes, index + 4 * width * height)
    # A pixel is four bytes, moved as one number. Written as a loop rather than
    # with `permutedims!` on a reshaped view, which is no faster and which the
    # compiler cannot work out ahead of time.
    image_converted = Base.cconvert(Ptr{RGBA{N0f8}}, image)
    bytes_converted = Base.cconvert(Ptr{UInt8}, bytes)
    GC.@preserve image_converted bytes_converted begin
        from = Ptr{UInt32}(Base.unsafe_convert(Ptr{RGBA{N0f8}}, image_converted))
        to = Ptr{UInt32}(Base.unsafe_convert(Ptr{UInt8}, bytes_converted) + index)
        for row in 1:height, column in 1:width
            unsafe_store!(to, unsafe_load(from, (column - 1) * height + row), (row - 1) * width + column)
        end
    end
    return
end

# The vertex color that draws a texture as it is, at `opacity`: white.
_opacity(opacity::N0f8) = RGBA{N0f8}(oneunit(N0f8), oneunit(N0f8), oneunit(N0f8), opacity)
_opacity(opacity::Real) = _opacity(_level(opacity))

"""
    draw_image!(window, image::AbstractMatrix{<:Colorant}, x, y; opacity = 1)

Draw a color image with its top-left corner at `(x, y)`, in pixels. One
element of `image` becomes exactly one pixel: `image[row, column]` lands at
`(x + column - 1, y + row - 1)`, with `x` and `y` rounded to whole pixels.

`image` holds any `Colors.jl` colors, for example `RGBA{N0f8}` (the type
[`screenshot`](@ref) returns), `RGB{Float32}` or `Gray`. Colors with an alpha
channel are blended over what is already there, and `opacity` scales the alpha
of the whole image.

The image is copied when this is called, so it may be changed right
afterwards, and the copy is kept only for the frame being drawn. Nothing
stays in the window: call this again in every frame that should show the
image. That makes it right for pictures that change, such as a live camera
image or a plot rendered elsewhere, and for ones shown only briefly. An image
that is drawn in every frame and never changes still costs a copy and an
upload per frame; [`add_to_atlas!`](@ref) avoids that for small images,
and [`draw_texture!`](@ref) shows a [`GPUTexture`](@ref) without copying it.

Like triangles and text, images are drawn in the order of the calls, are
clipped by [`push_clip!`](@ref), and appear on top of the 3D scene.
"""
function draw_image!(window::Window, image::AbstractMatrix{<:Colorant}, x::Real, y::Real;
                     opacity::Real = 1)
    _check_drawing(window)
    height, width = size(image)
    (width == 0 || height == 0) && return
    limit = window.max_texture_size
    max(width, height) <= limit || throw(ArgumentError(
        "the image is $(width)×$(height) but the graphics device supports at most $limit pixels per side"))
    _reserve_batch!(window, 6; texture = IMAGES_TEXTURE, sampler = Int32(SAMPLER_NEAREST),
                    mode = STRAIGHT_MODE) || return     # clipped away entirely
    push!(window.frame_images, FrameImage(length(window.image_bytes), width, height,
                                          length(window.vertices)))
    _append_rgba!(window.image_bytes, image)
    # Texture coordinates are relative to the image for now; where it goes in
    # the texture it shares with the frame's other images is decided at the end.
    left, top = round(Float64(x)), round(Float64(y))
    right, bottom = left + width, top + height
    color = _opacity(opacity)
    a, b = Vertex(left, top, 0, 0, color), Vertex(right, top, width, 0, color)
    c, d = Vertex(right, bottom, width, height, color), Vertex(left, bottom, 0, height, color)
    push!(window.vertices, a, b, c, a, c, d)
    return
end

"""
    draw_texture!(window, texture::Union{GPUTexture,TextureSlot}, rect::PixelRect;
                  crop, opacity = 1, sampler = SAMPLER_LINEAR)

Draw a [`GPUTexture`](@ref), or the view in a [`TextureSlot`](@ref), stretched over
`rect`, which is in pixels. Its colors are taken to have their alpha
multiplied in. `opacity` scales the alpha of the whole texture.
`sampler` says how it is looked up: [`SAMPLER_LINEAR`](@ref) mixes texels,
`SAMPLER_NEAREST` shows them, and a [`SamplerSlot`](@ref) does as its sampler does.
The interface is drawn flat, so `SAMPLER_ANISOTROPIC` adds nothing to it.

`crop` is the part of the texture to draw, a [`PixelRect`](@ref) in texels;
the whole texture, `PixelRect(0, 0, texture.width, texture.height)`, unless
given. With it, one texture can hold many pictures, such as a sheet of icons,
each drawn on its own; give each some space around it if the sampler mixes
texels or the texture has mipmaps, which mix in the texels next to the edge.
Beyond the texture's edges, the `..._REPEAT` samplers repeat it, and the
others its edge texels.

Nothing is copied: the texture is looked up when the frame is drawn, with
what it holds then. A texture that was drawn to earlier in the same
frame shows that, which puts a 3D view in a panel of the interface. The texture
must stay open until the frame has been handed over.

Like images, triangles and text, textures are drawn in the order of the
calls, are clipped by [`push_clip!`](@ref), and appear on top of the 3D scene.
"""
function draw_texture!(window::Window, texture::Union{GPUTexture,TextureSlot}, rect::PixelRect;
                       crop::PixelRect = PixelRect(0, 0, texture.width, texture.height),
                       opacity::Real = 1, sampler::Union{Integer,SamplerSlot} = SAMPLER_LINEAR)
    _check_drawing(window)
    texture.open || throw(ArgumentError("the texture is closed"))
    texture.graphics === window.graphics || throw(ArgumentError("the texture belongs to another window"))
    index = _sampler_index(window, sampler)
    _check_drawn_texture(window, texture, sampler)
    (rect.width > 0 && rect.height > 0) || return
    # Every texture has its alpha multiplied into its colors.
    _reserve_batch!(window, 6; texture = Int32(texture.index), sampler = index,
                    mode = PREMULTIPLIED_MODE) || return   # clipped away entirely
    left, top, right, bottom = rect.x, rect.y, rect.x + rect.width, rect.y + rect.height
    # In texels, as the shader takes them.
    u0, v0 = crop.x, crop.y
    u1, v1 = crop.x + crop.width, crop.y + crop.height
    color = _opacity(opacity)
    a, b = Vertex(left, top, u0, v0, color), Vertex(right, top, u1, v0, color)
    c, d = Vertex(right, bottom, u1, v1, color), Vertex(left, bottom, u0, v1, color)
    push!(window.vertices, a, b, c, a, c, d)
    return
end

# The interface's shader looks a texture up as colors, with the sampler it is
# given: throw if that cannot be done with the texture's format on every
# device. A view or a sampler made with Vulkan is not known here.
_check_drawn_texture(window::Window, texture::TextureSlot, sampler) = nothing
# What the window may do with the texture's format was looked up when the
# texture was made, so this is a few comparisons for every texture drawn.
function _check_drawn_texture(window::Window, texture::GPUTexture, sampler)
    texture.integers && throw(ArgumentError(
        "the interface draws textures of colors and of numbers that are not integers; this one is of `" *
        _format_name(texture.format) * "`. Draw it with a pipeline of your own"))
    sampler isa Integer || return
    sampler == SAMPLER_SHADOW && throw(ArgumentError(
        "`SAMPLER_SHADOW` compares depths, in a shader of your own (`sampler2DShadow`); the interface " *
        "looks a texture up, with a sampler such as `SAMPLER_NEAREST`"))
    (texture.uses & FORMAT_MIX != 0 || !_sampler_mixes(sampler)) && return
    _format_error(texture.format, FORMAT_MIX,
        "to draw the texture with a sampler that mixes texels (`SAMPLER_NEAREST` does not)")
end

# Whether one of the window's own samplers mixes texels.
_sampler_mixes(index::Integer) = index in (SAMPLER_LINEAR, SAMPLER_ANISOTROPIC,
                                           SAMPLER_LINEAR_REPEAT, SAMPLER_ANISOTROPIC_REPEAT)

# The index of a sampler in the window's array of samplers.
function _sampler_index(window::Window, slot::SamplerSlot)
    slot.open || throw(ArgumentError("the sampler's slot is closed"))
    slot.graphics === window.graphics || throw(ArgumentError("the sampler's slot belongs to another window"))
    return Int32(slot.index)
end
function _sampler_index(window::Window, index::Integer)
    0 <= index <= SAMPLER_SHADOW || throw(ArgumentError(
        "the window's own samplers are 0 to $(Int(SAMPLER_SHADOW)), such as `SAMPLER_LINEAR`; " *
        "give a sampler of yours as its `SamplerSlot`"))
    return Int32(index)
end

# Give each of the frame's images a place in the texture they share, filling
# rows from left to right, and point their vertices at it.
function _pack_images!(window::Window)
    images = window.frame_images
    places = empty!(window.image_places)
    isempty(images) && return
    limit = window.max_texture_size
    row_width = clamp(maximum(image -> image.width, images), min(2048, limit), limit)
    x = y = row_height = used_width = 0
    for image in images
        if x + image.width > row_width
            x, y, row_height = 0, y + row_height, 0
        end
        push!(places, (x, y))
        x += image.width
        used_width = max(used_width, x)
        row_height = max(row_height, image.height)
    end
    y + row_height <= limit || throw(ArgumentError(
        "the images drawn in this frame do not fit in one texture of the graphics device " *
        "($(limit)×$(limit) pixels)"))
    window.image_canvas = (used_width, y + row_height)
    vertices = window.vertices
    for (image, (u, v)) in zip(images, places), index in image.vertex + 1:image.vertex + 6
        vertex = vertices[index]
        vertices[index] = Vertex(vertex.x, vertex.y, vertex.u + u, vertex.v + v, vertex.color)
    end
    return
end

"""
    Commands

One frame being recorded, from [`begin_commands!`](@ref) to [`submit_commands!`](@ref).

# Fields
- `window::Window`
- `command_buffer::VkCommandBuffer`: what the frame's commands are recorded
  into. It is recording, and no render pass has begun.
- `image::VkImage`, `view::VkImageView`: what the frame is drawn to and the
  display shows, of the format `window.color_format`. During the frame it is
  in the layout `VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL`, which is where
  `submit_commands!` expects to find it. Its contents are undefined at the start.
- `width::Int`, `height::Int`: the size of `image`, which is `window.size`.
- `depth_image::VkImage`, `depth_view::VkImageView`: the depth image of the
  window's own render pass, of the format `window.depth_format` and the size
  of `image`, in the layout `VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL`.
  Its contents are undefined at the start too.

The images are replaced when the window is resized, so what is made from them
or for their size is good for one frame, or until `width` and `height` change.
"""
struct Commands
    window::Window
    command_buffer::VkCommandBuffer
    image::VkImage
    view::VkImageView
    width::Int
    height::Int
    depth_image::VkImage
    depth_view::VkImageView
    image_index::Int    # in the swapchain; not public
    serial::Int         # matches `window.pending` while the frame is being recorded; not public
end

Base.show(io::IO, commands::Commands) = print(io, "Commands(", commands.width, "×", commands.height, ")")

_check_frame(commands::Commands) = commands.window.pending == commands.serial || throw(ArgumentError(
    "this frame is over: it was ended, another was started with `begin_drawing!`, or the window was closed"))

# What every frame ends with, drawn or dropped.
function _frame_over!(window::Window)
    window.handle == C_NULL || _frame_done()
    window.frames_left -= 1
    window.frames_left == 0 && should_close!(window, true)       # the frame limit is reached
    # Let other tasks run once per frame. Julia services timers and I/O for
    # every thread from its first thread, so an application loop running there
    # without ever yielding would stall the rest of the program.
    yield()
    return
end

"""
    end_drawing!(window) -> Bool

Finish the frame started by [`begin_drawing!`](@ref) and hand it over to be
drawn and shown: the interface, over `window.background`. This is all an
application needs that draws with widgets, text and triangles only. One that
also draws with Vulkan itself uses [`begin_commands!`](@ref) instead, and what is
said here about waiting holds for its [`submit_commands!`](@ref).

Frames that have been handed over wait in a queue for the display, which takes
one each time it refreshes, once the GPU has finished drawing it.
`end_drawing!` puts the frame in that queue and then waits, first for the GPU
to finish drawing the frame, then for the display to take it. The next frame
is therefore not started while this one is still being drawn, and frames
cannot pile up. A queue of frames is a delay between what the user does and what the
screen shows, and while a window is resized it is a window that keeps changing
size after the mouse has stopped.

So a loop that calls this is held to the rate of the display, or to the rate
of the GPU if that is slower, and the place it is held is here, at the end of
a frame: what the loop does next, reading input for the following frame,
happens after the wait and is as fresh as it can be. Few frames are drawn
that are not shown.

The two waits differ:
- The GPU is always waited for, on every system and for as long as it takes.
  This holds for windows that are not shown (`headless = true`) as well.
- The display is waited for only where something says when it has taken a
  frame, and for at most $(FRAME_WAIT_NS ÷ 1_000_000) ms after the GPU has finished: the window
  system on Wayland, and on X11 the graphics driver, if it has
  `VK_KHR_present_wait`. A window that is covered is not asked for frames, and is
  then drawn about ten times a second. Elsewhere the graphics driver holds the
  loop to the display's rate, and one or two finished frames can be waiting.

Frames are always shown whole, one per refresh of the display; there is no
option to show them faster or with tearing.

Returns `true` if the frame was submitted. Returns `false` if it was dropped
because the window cannot be seen (`window.visible` is `false`), or was resized after
`begin_drawing!`; in the last case a `EventTags.resize` event is on its way and the
application should simply draw again.

`end_drawing!` yields to other tasks once before it returns, so a loop that
draws every frame does not have to yield itself to keep timers, I/O and other
tasks going.
"""
function end_drawing!(window::Window)
    commands = begin_commands!(window)
    commands === nothing && return false
    begin_pass!(commands)
    draw_gui!(commands)
    submit_commands!(commands)
    return true
end

"""
    begin_commands!(window) -> Union{Commands,Nothing}

Finish what [`begin_drawing!`](@ref) started, as [`end_drawing!`](@ref) does,
but instead of drawing the frame, return it for the application to record:
its render passes, with whatever they draw, and the interface in one of them.
[`submit_commands!`](@ref) then hands it over.

```julia
begin_drawing!(window)
# ... widgets, draw_text!, draw_tri! ...
commands = begin_commands!(window)
if commands !== nothing
    begin_pass!(commands)                  # the window's own render pass
    draw_pipeline!(commands.command_buffer, pipeline, constants; vertices = 36)
    draw_gui!(commands)                    # the interface, over what was drawn
    submit_commands!(commands)             # ends the pass, too
end
```

`commands.command_buffer` is recording and no render pass has begun, so anything
can be recorded: copies, compute, and render passes of your own, to images of
your own or to `commands.view`, before, after or instead of the window's own
pass. See [`Commands`](@ref) for what a frame offers, [`begin_pass!`](@ref) for
beginning a render pass of your own, and [`draw_gui!`](@ref) for drawing the
interface in it.

Returns `nothing` if the frame is dropped, for the reasons `end_drawing!`
returns `false`. There is then nothing to end.

After this, nothing more can be added to the interface until the next
`begin_drawing!`. A frame that is not ended, because of an error for one, is
discarded by the next `begin_drawing!`.

The window's textures and samplers are bound for the whole frame, so neither
[`draw_pipeline!`](@ref) nor [`draw_gui!`](@ref) binds anything; see
[`FrontPane.pipeline_layout`](@ref) for pipelines made with Vulkan itself.

Anything the recorded commands refer to (buffers, images, pipelines) must stay
alive and unchanged until `submit_commands!` returns.
"""
function begin_commands!(window::Window)
    _check_open(window)
    _check_drawing(window)
    window.drawing = false
    open_areas = length(window.gui.scroll_stack)
    open_areas == 0 || throw(ArgumentError(
        "`end_drawing!` with $open_areas `begin_scroll!` not yet ended"))
    overlays = length(window.gui.layer_stack) - 1
    overlays == 0 || throw(ArgumentError(
        "`end_drawing!` with $overlays `push_overlay!` not yet popped"))
    isempty(window.clips) || throw(ArgumentError(
        "`end_drawing!` with $(length(window.clips)) `push_clip!` not yet popped"))
    _end_gui_frame!(window)
    _pack_images!(window)
    width, height = window.size
    # A frame nobody can see is not drawn; the GPU has better things to do.
    index = window.visible && width > 0 && height > 0 ? _begin_frame!(window) : nothing
    if index === nothing
        _frame_over!(window)
        return nothing
    end
    target = window.target::Target
    window.in_pass = false
    window.pass_target = window.pass_depth = nothing
    window.graphics.pass_known = false
    window.pending = window.frame
    return Commands(window, window.graphics.frame_commands,
                 target.color_images[index + 1], target.color_views[index + 1],
                 target.width, target.height, target.depth_image, target.depth_view,
                 index, window.pending)
end

"""
    begin_pass!(commands)
    begin_pass!(commands, texture::GPUTexture; depth = nothing, background = window.background)
    begin_pass!(commands, info::VkChain{VkRenderingInfo})

Begin a render pass on the frame's command buffer. [`end_pass!`](@ref) ends
it, and so does [`submit_commands!`](@ref) if it is still in progress then.

The first form begins the window's own: it draws to the frame's image, with
the frame's depth image, and starts with the color cleared to
`window.background` and the depth to 1.0. The viewport and the scissor are set
to the whole window. A [`GPUPipeline`](@ref) draws in this pass unless it was
made for other formats.

The second form begins a render pass that draws to a [`GPUTexture`](@ref)
instead, one that was made with nothing in it, to be drawn to. The viewport
and the scissor are set to the whole texture. It starts with the color
cleared to `background`, or with what was drawn to the texture before if
that is `nothing`. `depth` is the depth image of the pass: another texture
of the same size, made with a format of depths, which starts cleared to 1.0.
Without one the pass has no depth image, and the pipelines that draw in it
are made with `depth_format = VK_FORMAT_UNDEFINED`. When the pass ends,
shaders can look up what was drawn, the depths too, and
[`draw_texture!`](@ref) can show it in the interface:

```julia
view = GPUTexture(window, 512, 512)                 # once
depth = GPUTexture(window, 512, 512; format = window.depth_format)

begin_drawing!(window)
draw_texture!(window, view, PixelRect(20, 20, 512, 512))   # where it goes in the interface
commands = begin_commands!(window)
if commands !== nothing
    begin_pass!(commands, view; depth)              # the scene, to the texture
    draw_pipeline!(commands.command_buffer, pipeline, constants; vertices = 36)
    end_pass!(commands)
    begin_pass!(commands)                           # the window, with the interface
    draw_gui!(commands)
    submit_commands!(commands)
end
```

The third form begins a render pass of your own, which `info`, a
`VkRenderingInfo` made with `@vkstruct`, describes: the images it draws to,
how they start, and how they end. This is Vulkan's `vkCmdBeginRendering`;
there are no render pass or framebuffer objects.

```julia
using FrontPane: @vkstruct, clear_value
begin_pass!(commands, @vkstruct VkRenderingInfo(
    renderArea = VkRect2D(VkOffset2D(0, 0), VkExtent2D(commands.width, commands.height)), layerCount = 1,
    pColorAttachments = VkRenderingAttachmentInfo(imageView = commands.view,
        imageLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
        loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR, clearValue = clear_value(0, 0, 0))))
```

The viewport and the scissor are not set for you in the third form. Pipelines that
draw in the pass must have been made for the formats of its attachments and
their samples per pixel; see the keywords of [`GPUPipeline`](@ref) and
[`draw_gui!`](@ref). In the first two forms, [`draw_pipeline!`](@ref) and
`draw_gui!` throw an `ArgumentError` for a pipeline that was not: one made
for a pass with depths, say, in a pass to a texture without `depth`. In the
third the formats are yours to get right.
"""
function begin_pass!(commands::Commands)
    _check_no_pass(commands)
    window = commands.window
    _begin_pass!(window, commands.command_buffer, commands.image_index)
    window.in_pass = true
    _pass_formats!(window.graphics, window.color_format, window.depth_format)
    return nothing
end

function begin_pass!(commands::Commands, info::VkChain{VkRenderingInfo})
    _check_no_pass(commands)
    vkCmdBeginRendering(commands, commands.command_buffer, info)
    commands.window.in_pass = true
    return nothing
end

function begin_pass!(commands::Commands, texture::GPUTexture; depth::Union{Nothing,GPUTexture} = nothing,
                     background::Union{Nothing,Colorant} = commands.window.background)
    _check_no_pass(commands)
    window = commands.window
    _check_pass_texture(window, texture, VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT)
    if depth !== nothing
        _check_pass_texture(window, depth, VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT)
        (depth.width, depth.height) == (texture.width, texture.height) || throw(ArgumentError(
            "the texture of depths is $(depth.width)×$(depth.height) but the texture drawn to is " *
            "$(texture.width)×$(texture.height)"))
    end
    cmd = commands.command_buffer
    keep = background === nothing
    # Whatever looked the textures up before is done with them first.
    _transition!(window, cmd, texture.handle, VK_ACCESS_SHADER_READ_BIT,
        VK_ACCESS_COLOR_ATTACHMENT_READ_BIT | VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
        keep ? VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL : VK_IMAGE_LAYOUT_UNDEFINED,
        VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT,
        VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT)
    if depth !== nothing
        _transition!(window, cmd, depth.handle, VK_ACCESS_SHADER_READ_BIT,
            VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_READ_BIT | VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT,
            VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
            VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, _DEPTH_STAGES; aspect = VK_IMAGE_ASPECT_DEPTH_BIT)
    end
    clear = keep ? (0.0f0, 0.0f0, 0.0f0, 0.0f0) : _linear_premultiplied(convert(RGBA{Float32}, background))
    area = VkRect2D(VkOffset2D(0, 0), VkExtent2D(texture.width, texture.height))
    # Kept when the pass ends, for shaders to look up.
    depth_attachment = @vkstruct VkRenderingAttachmentInfo(
        imageView = depth === nothing ? VkImageView(C_NULL) : depth.view,
        imageLayout = VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL, loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR,
        storeOp = VK_ATTACHMENT_STORE_OP_STORE, clearValue = _vk_clear_depth(1.0f0))
    info = @vkstruct VkRenderingInfo(renderArea = area, layerCount = 1,
        pColorAttachments = VkRenderingAttachmentInfo(imageView = texture.view,
            imageLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            loadOp = keep ? VK_ATTACHMENT_LOAD_OP_LOAD : VK_ATTACHMENT_LOAD_OP_CLEAR,
            clearValue = _vk_clear_color(clear)),
        pDepthAttachment = depth === nothing ? nothing : depth_attachment)
    vkCmdBeginRendering(window, cmd, info)
    vkCmdSetViewport(window, cmd, 0, 1, Ref(VkViewport(0, 0, texture.width, texture.height, 0, 1)))
    vkCmdSetScissor(window, cmd, 0, 1, Ref(area))
    window.pass_target = texture
    window.pass_depth = depth
    window.in_pass = true
    _pass_formats!(window.graphics, texture.format, depth === nothing ? VK_FORMAT_UNDEFINED : depth.format)
    return nothing
end

# The formats of the pass that begins: see `_check_pass`.
function _pass_formats!(g::Graphics, color_format::VkFormat, depth_format::VkFormat)
    g.pass_known, g.pass_color, g.pass_depth = true, color_format, depth_format
    return
end

const _DEPTH_STAGES = VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT | VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT

# A texture that a pass is to draw to must have been made for that.
function _check_pass_texture(window::Window, texture::GPUTexture, needed)
    texture.open || throw(ArgumentError("the texture is closed"))
    texture.graphics === window.graphics || throw(ArgumentError("the texture belongs to another window"))
    texture.usage & _flags(needed) != 0 || throw(ArgumentError(
        needed == VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT ?
        "the texture was not made to be drawn to; make one with `GPUTexture(window, width, height)`" :
        "the texture was not made to hold the depths of a pass; make one with " *
        "`GPUTexture(window, width, height; format = window.depth_format)`"))
    return
end

# End the render pass in progress. The textures that it drew to are textures
# for shaders again.
function _end_pass!(window::Window, cmd::VkCommandBuffer)
    vkCmdEndRendering(window, cmd)
    target, depth = window.pass_target, window.pass_depth
    if target !== nothing
        _transition!(window, cmd, target.handle, VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT, VK_ACCESS_SHADER_READ_BIT,
            VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
            VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT)
    end
    if depth !== nothing
        _transition!(window, cmd, depth.handle, VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT, VK_ACCESS_SHADER_READ_BIT,
            VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
            _DEPTH_STAGES, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT; aspect = VK_IMAGE_ASPECT_DEPTH_BIT)
    end
    window.pass_target = window.pass_depth = nothing
    window.in_pass = false
    window.graphics.pass_known = false
    return
end

function _check_no_pass(commands::Commands)
    _check_frame(commands)
    commands.window.in_pass && throw(ArgumentError(
        "a render pass is in progress; end it with `end_pass!` before beginning another"))
    return
end

"""
    end_pass!(commands)

End the render pass that [`begin_pass!`](@ref) began, in either form. This is
needed before another pass, or before commands that cannot be in one, such as
copies and compute. The last pass of a frame can be left to
[`submit_commands!`](@ref).
"""
function end_pass!(commands::Commands)
    _check_frame(commands)
    commands.window.in_pass || throw(ArgumentError("no render pass that `begin_pass!` began is in progress"))
    _end_pass!(commands.window, commands.command_buffer)
    return nothing
end

"""
    draw_gui!(commands; color_format, depth_format, stencil_format = VK_FORMAT_UNDEFINED,
              samples = VK_SAMPLE_COUNT_1_BIT)

Record the interface (everything drawn since [`begin_drawing!`](@ref) with
widgets, text, images and triangles) into the render pass that is in progress
on the frame's command buffer. It goes over what the pass has drawn so far,
and under what it draws afterwards.

The keywords describe the render pass. In one that [`begin_pass!`](@ref)
began for the window or for a texture they are not needed: the formats are
those of the pass, with no depths in a pass to a texture that was given
none, and saying others is an `ArgumentError`. In a render pass that you
described yourself, with a `VkRenderingInfo` or with Vulkan, give the formats
of its color attachment and of its depth and stencil attachments,
`VK_FORMAT_UNDEFINED` for one it does not have, and the samples per pixel;
their defaults are then the window's own. The pass must have one color
attachment. The interface neither reads nor writes depth. It writes colors in
linear light, with alpha multiplied in, so the color attachment should have
an sRGB format, like `window.color_format`, or a floating-point one that a
later pass encodes.

A pipeline is made the first time each combination is used and kept until the
window closes.

The pipeline, the viewport, the scissor and the push constants of the command
buffer are not what they were afterwards. Drawing the interface more than
once in a frame is fine.
"""
function draw_gui!(commands::Commands; color_format::VkFormat = _pass_color(commands.window),
                   depth_format::VkFormat = _pass_depth(commands.window),
                   stencil_format::VkFormat = VK_FORMAT_UNDEFINED,
                   samples::VkSampleCountFlagBits = VK_SAMPLE_COUNT_1_BIT)
    _check_frame(commands)
    window = commands.window
    _check_pass(window.graphics, color_format, depth_format, samples, true)
    pipeline = _gui_pipeline!(window.graphics, color_format, depth_format, stencil_format, samples)
    _record_gui!(window, pipeline)
    return nothing
end

# The formats of the pass in progress where they are known, and the window's
# own otherwise: what `draw_gui!` draws for unless told.
_pass_color(window::Window) = window.graphics.pass_known ? window.graphics.pass_color : window.color_format
_pass_depth(window::Window) = window.graphics.pass_known ? window.graphics.pass_depth : window.depth_format

"""
    submit_commands!(commands)

Hand the frame over to be drawn and shown, and wait for that as
[`end_drawing!`](@ref) describes. A render pass that [`begin_pass!`](@ref)
began and that is still in progress is ended first. `commands.image` must be
in the layout it had when the frame began.

When this returns the GPU has finished the frame, so the buffers it read can
be filled again for the next one.
Like `end_drawing!`, it yields to other tasks once.
"""
function submit_commands!(commands::Commands)
    _check_frame(commands)
    window = commands.window
    window.in_pass && _end_pass!(window, commands.command_buffer)
    window.pending = 0
    _end_frame!(window, commands.image_index)
    _frame_over!(window)
    return nothing
end

"""
    screenshot(window) -> Matrix{RGBA{N0f8}}

Return the last frame of a headless window as an image, indexed
`image[row, column]` with `image[1, 1]` at the top-left. The colors are
sRGB-encoded with straight alpha, like any other `Colors.jl` color, so the
image can be given back to [`draw_image!`](@ref) or saved as it is, as a PNG
file with [`write_png`](@ref). The drawing functions never lower a pixel's
alpha, so it is below 1 only where `window.background` is translucent and
nothing opaque was drawn over it. Fully transparent pixels are black.
"""
function screenshot(window::Window)
    _check_open(window)
    window.handle == C_NULL || throw(ArgumentError(
        "`screenshot` is only available for windows opened with `headless = true`"))
    return _read_pixels(window)
end
