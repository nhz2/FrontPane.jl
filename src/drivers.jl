# The Vulkan drivers that come with FrontPane.
#
# - Lavapipe, Mesa's software renderer, is what `software = true` draws with:
#   headless windows, tests and precompile workloads need no GPU.
# - KosmicKrisp, Mesa's driver for Apple GPUs, on macOS, which has none of its
#   own. It is built for Apple silicon only, and needs macOS 26 or later.
#
# Lavapipe comes from the Lavapipe_headless_jll package, whose build links
# against no window-system libraries. That package loads it, and the libraries
# it links against, when FrontPane is loaded; it is not called until it is
# needed. KosmicKrisp comes from the KosmicKrisp_jll package, which only
# finds it: it is loaded here, when it is needed, since it does not load on a
# macOS older than 26.
#
# No Vulkan loader comes with FrontPane. Where one of these drivers is all an
# instance needs, it is called directly, without a loader: its own
# `vk_icdGetInstanceProcAddr` is the instance's `vkGetInstanceProcAddr` (see
# "Which driver a call goes to" in vulkan.jl). Where the system has a loader
# and it is wanted, for its GPU drivers, a driver of ours is handed to that
# loader, for the one instance that wants it
# (`VK_LUNARG_direct_driver_loading`). The usual way to tell the loader about
# a driver is an environment variable, which this deliberately avoids: it
# would change the whole process, make the driver show up for every other
# user of Vulkan in it, and only work if it happened before the loader first
# looked.
#
# The validation layer comes with FrontPane too, and is put over a driver or
# over the system's loader without a loader's help: see layers.jl.

using Lavapipe_headless_jll: Lavapipe_headless_jll
# KosmicKrisp_jll has a build for Apple silicon Macs only; elsewhere it is not
# loaded at all.
@static if Sys.isapple() && Sys.ARCH === :aarch64
    using KosmicKrisp_jll: KosmicKrisp_jll
end
# The libraries KosmicKrisp and the validation layer link against have to be
# loaded before they are.
using Zlib_jll: Zlib_jll
using CompilerSupportLibraries_jll: CompilerSupportLibraries_jll

# Which artifact of the validation layer is for this kind of machine is worked
# out when the package is precompiled; where it is is looked up when it is
# needed, since that differs from one machine to the next.
const VALIDATION_LAYER_ARTIFACT =
    let toml = joinpath(dirname(@__DIR__), "Artifacts.toml")
        include_dependency(toml)
        Artifacts.artifact_hash("Vulkan_ValidationLayers", toml)
    end

const DRIVER_LOCK = ReentrantLock()
# The entry point of each driver once it is loaded: `vk_icdGetInstanceProcAddr`.
const LAVAPIPE_ENTRY = Ref{Ptr{Cvoid}}(C_NULL)
const KOSMICKRISP_ENTRY = Ref{Ptr{Cvoid}}(C_NULL)

function __init__()
    # A precompile workload loads Lavapipe; the address it got means nothing here.
    LAVAPIPE_ENTRY[] = C_NULL
    KOSMICKRISP_ENTRY[] = C_NULL
    SYSTEM_LOADER_ENTRY[] = C_NULL
    SYSTEM_LOADER_LOOKED[] = false
    # The same for the validation layer, if a workload asked for validation.
    VALIDATION_LAYER_ENTRY[] = C_NULL
    VALIDATION_LAYER_LOOKED[] = false
    VALIDATION_LAYER_PROBLEM[] = ""
    empty!(VALIDATION_LAYER_EXTENSIONS)
    empty!(LAYERED_INSTANCES)
    empty!(LAYERED_DEVICES)
    return
end

# Load KosmicKrisp and return its entry point; a null pointer if this machine
# has no build of it (anything but an Apple silicon Mac), or it does not load
# here (a macOS older than 26).
function _load_kosmickrisp()
    @static if Sys.isapple() && Sys.ARCH === :aarch64
        KosmicKrisp_jll.is_available() || return C_NULL
        handle = Libdl.dlopen(KosmicKrisp_jll.libvulkan_kosmickrisp_path,
                              Libdl.RTLD_LAZY | Libdl.RTLD_DEEPBIND; throw_error = false)
        handle === nothing && return C_NULL
        return something(Libdl.dlsym(handle, :vk_icdGetInstanceProcAddr; throw_error = false), C_NULL)
    else
        return C_NULL
    end
end

function _lavapipe_entry()
    @lock DRIVER_LOCK begin
        if LAVAPIPE_ENTRY[] == C_NULL
            # Lavapipe_headless_jll has no build for some machines, FreeBSD
            # among them.
            entry = Lavapipe_headless_jll.is_available() ?
                something(Libdl.dlsym(Lavapipe_headless_jll.libvulkan_lvp_handle,
                                      :vk_icdGetInstanceProcAddr; throw_error = false), C_NULL) :
                C_NULL
            LAVAPIPE_ENTRY[] = entry == C_NULL ? C_NULL : _negotiate(entry)
        end
        return LAVAPIPE_ENTRY[]
    end
end

function _kosmickrisp_entry()
    @lock DRIVER_LOCK begin
        if KOSMICKRISP_ENTRY[] == C_NULL
            @static isdefined(Zlib_jll, :eager_mode) && Zlib_jll.eager_mode()
            entry = _load_kosmickrisp()
            KOSMICKRISP_ENTRY[] = entry == C_NULL ? C_NULL : _negotiate(entry)
        end
        return KOSMICKRISP_ENTRY[]
    end
end

# --- The Vulkan loader of the system.
#
# Windows and most Linux systems with a GPU driver have one: it comes with
# the driver. macOS has none, unless the Vulkan SDK is installed. It is
# looked for, not brought along.

const SYSTEM_LOADER_NAMES = Sys.iswindows() ? ["vulkan-1.dll"] :
                            Sys.isapple() ? ["libvulkan.1.dylib", "libvulkan.dylib"] :
                            ["libvulkan.so.1"]
const SYSTEM_LOADER_ENTRY = Ref{Ptr{Cvoid}}(C_NULL)
const SYSTEM_LOADER_LOOKED = Ref(false)

# The loader's `vkGetInstanceProcAddr`, or a null pointer if there is none.
function _system_loader_entry()
    @lock DRIVER_LOCK begin
        if !SYSTEM_LOADER_LOOKED[]
            SYSTEM_LOADER_LOOKED[] = true
            for name in SYSTEM_LOADER_NAMES
                handle = Libdl.dlopen(name, Libdl.RTLD_LAZY; throw_error = false)
                handle === nothing && continue
                entry = Libdl.dlsym(handle, :vkGetInstanceProcAddr; throw_error = false)
                entry === nothing && continue
                SYSTEM_LOADER_ENTRY[] = entry
                break
            end
        end
        return SYSTEM_LOADER_ENTRY[]
    end
end

# A function that is not of an instance, from a `vkGetInstanceProcAddr`.
_vk_global(entry::Ptr{Cvoid}, name::String) =
    ccall(entry, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring), C_NULL, name)

function _instance_extension_names(vk::VulkanFunctions)
    _vk_function_or_null(vk, :vkEnumerateInstanceExtensionProperties) == C_NULL && return Set{String}()
    return Set{String}(extension.extensionName for extension in
        @vklist VkExtensionProperties vkEnumerateInstanceExtensionProperties(vk, C_NULL))
end

# --- Which driver a new instance gets.

struct Driver
    entry::Ptr{Cvoid}       # the `vkGetInstanceProcAddr` the instance's functions come from
    loader::Bool            # whether a Vulkan loader, rather than a single driver, answers them
    direct::Ptr{Cvoid}      # with a loader: a driver to hand it with the instance, next to its own
    layered::Bool           # whether the validation layer is over that, in `entry` (see layers.jl)
end

# A driver used without a loader is told the version of the loader's driver
# interface a loader would tell it, as the first thing, as a loader would.
function _negotiate(entry::Ptr{Cvoid})
    negotiate = _vk_global(entry, "vk_icdNegotiateLoaderICDInterfaceVersion")
    negotiate == C_NULL || ccall(negotiate, Int32, (Ptr{UInt32},), Ref{UInt32}(7))
    return entry
end

# Where the functions of a new instance come from; `nothing` if nowhere.
#
# - Software: Lavapipe on its own. A loader would only stand between the two,
#   and would have to be new enough to take a driver handed to it.
# - On Linux and Windows: the system's loader, which knows the GPU drivers.
#   Without one there is no GPU driver either, and windows fall back to
#   software (see `_open_window`).
# - On macOS: KosmicKrisp on its own, or, with the Vulkan SDK installed,
#   handed to the SDK's loader next to whatever that knows of. Where
#   KosmicKrisp does not load (an Intel Mac, a macOS older than 26) and there
#   is no loader, windows fall back to software (see `_open_window`).
#
# With validation, the validation layer that comes with FrontPane is put over
# whichever it is (see layers.jl). Where it cannot be, the instance is made
# without it, and `_create_instance!` says so, with `_no_validation_reason`.
function _driver(software::Bool, validation::Bool)
    layered = validation && _validation_layer_entry() != C_NULL
    loader = _system_loader_entry()
    if software
        lavapipe = _lavapipe_entry()
        lavapipe == C_NULL && return nothing
        return Driver(layered ? _layered_entry(BELOW_LAVAPIPE) : lavapipe, false, C_NULL, layered)
    end
    @static if Sys.isapple()
        kosmickrisp = _kosmickrisp_entry()
        if loader != C_NULL
            return Driver(layered ? _layered_entry(BELOW_LOADER) : loader, true, kosmickrisp, layered)
        end
        kosmickrisp == C_NULL && return nothing
        return Driver(layered ? _layered_entry(BELOW_KOSMICKRISP) : kosmickrisp, false, C_NULL, layered)
    else
        loader == C_NULL && return nothing
        return Driver(layered ? _layered_entry(BELOW_LOADER) : loader, true, C_NULL, layered)
    end
end

# Why an instance that was to be validated is not, when `_driver` left the layer out.
function _no_validation_reason()
    return "the Vulkan validation layer that comes with FrontPane cannot be used: " * _validation_layer_problem()
end

# Why there is no instance, when `_driver` found nothing.
_no_driver_reason(software::Bool) =
    software ? "Lavapipe, the software renderer that comes with FrontPane, could not be loaded" :
    Sys.isapple() ? "KosmicKrisp, the driver for Apple GPUs that comes with FrontPane, could not be loaded " *
                    "(it needs Apple silicon and macOS 26 or later)" :
    "this system has no Vulkan loader (" * join(SYSTEM_LOADER_NAMES, ", ") * "), which comes with a GPU driver"
