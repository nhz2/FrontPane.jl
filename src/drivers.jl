# The Vulkan drivers that come with FrontPane.
#
# - Lavapipe, Mesa's software renderer, is what `software = true` draws with:
#   headless windows, tests and precompile workloads need no GPU.
# - MoltenVK, on macOS, is the driver for Apple GPUs. macOS has none of its own.
#
# Both are artifacts of this package (see Artifacts.toml): the archives that
# the Lavapipe_headless_jll and MoltenVK_jll packages are built from, used here
# without those packages. The headless build of Lavapipe links against no
# window-system libraries.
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

# The libraries Lavapipe links against have to be loaded before it is.
using Zlib_jll: Zlib_jll
using Zstd_jll: Zstd_jll
using CompilerSupportLibraries_jll: CompilerSupportLibraries_jll
@static if X11_OR_WAYLAND
    using libdrm_jll: libdrm_jll
end

# Which artifacts are for this kind of machine is worked out when the package
# is precompiled; where they are is looked up when they are needed, since that
# differs from one machine to the next.
const LAVAPIPE_ARTIFACT, MOLTENVK_ARTIFACT, VALIDATION_LAYER_ARTIFACT =
    let toml = joinpath(dirname(@__DIR__), "Artifacts.toml")
        include_dependency(toml)
        (Artifacts.artifact_hash("Lavapipe", toml),
         Sys.isapple() ? Artifacts.artifact_hash("MoltenVK", toml) : nothing,
         Artifacts.artifact_hash("Vulkan_ValidationLayers", toml))
    end

const LAVAPIPE_LIBRARY = Sys.iswindows() ? joinpath("bin", "vulkan_lvp.dll") :
                         Sys.isapple() ? joinpath("lib", "libvulkan_lvp.dylib") :
                         joinpath("lib", "libvulkan_lvp.so")
const MOLTENVK_LIBRARY = joinpath("lib", "libMoltenVK.dylib")

const DRIVER_LOCK = ReentrantLock()
# The entry point of each driver once it is loaded: `vk_icdGetInstanceProcAddr`.
const LAVAPIPE_ENTRY = Ref{Ptr{Cvoid}}(C_NULL)
const MOLTENVK_ENTRY = Ref{Ptr{Cvoid}}(C_NULL)

function __init__()
    # A precompile workload loads Lavapipe; the address it got means nothing here.
    LAVAPIPE_ENTRY[] = C_NULL
    MOLTENVK_ENTRY[] = C_NULL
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

# Binary packages of the newer kind only load their library when it is first
# used. Lavapipe uses these libraries without telling Julia, so load them now.
function _load_lavapipe_dependencies()
    @static isdefined(Zlib_jll, :eager_mode) && Zlib_jll.eager_mode()
    @static isdefined(Zstd_jll, :eager_mode) && Zstd_jll.eager_mode()
    @static isdefined(CompilerSupportLibraries_jll, :eager_mode) &&
        CompilerSupportLibraries_jll.eager_mode()
    return
end

# Load a driver from its artifact and return its entry point; a null pointer
# if this machine has no build of it or it is not installed.
function _load_driver(artifact::Union{Nothing,Base.SHA1}, library::String)
    artifact === nothing && return C_NULL
    path = joinpath(Artifacts.artifact_path(artifact), library)
    isfile(path) || return C_NULL
    handle = Libdl.dlopen(path, Libdl.RTLD_LAZY | Libdl.RTLD_DEEPBIND)
    return something(Libdl.dlsym(handle, :vk_icdGetInstanceProcAddr; throw_error = false), C_NULL)
end

function _lavapipe_entry()
    @lock DRIVER_LOCK begin
        if LAVAPIPE_ENTRY[] == C_NULL
            _load_lavapipe_dependencies()
            entry = _load_driver(LAVAPIPE_ARTIFACT, LAVAPIPE_LIBRARY)
            LAVAPIPE_ENTRY[] = entry == C_NULL ? C_NULL : _negotiate(entry)
        end
        return LAVAPIPE_ENTRY[]
    end
end

function _moltenvk_entry()
    @lock DRIVER_LOCK begin
        MOLTENVK_ENTRY[] == C_NULL &&
            (MOLTENVK_ENTRY[] = _load_driver(MOLTENVK_ARTIFACT, MOLTENVK_LIBRARY))
        return MOLTENVK_ENTRY[]
    end
end

# MoltenVK cannot be handed to the loader as it is. A driver handed over
# directly has to speak version 7 or later of the loader's driver interface,
# and MoltenVK says it speaks version 5, so the loader skips it and finds no
# driver at all (VK_ERROR_INCOMPATIBLE_DRIVER). What versions 6 and 7 add,
# MoltenVK already does or has no use for: 6 is about Windows adapters, and 7
# asks that the driver's `vk_icd*` functions be reachable through its
# `vk_icdGetInstanceProcAddr`, which MoltenVK's are. So it is handed over
# behind this entry point, which says 7 and passes everything else on.
# Once a MoltenVK that says 7 itself is out, this can go:
# https://github.com/KhronosGroup/MoltenVK/issues/2663
#
# Also known: with a debug-utils messenger (`validation = true`), MoltenVK
# can overwrite the loader's word at the start of a VkDevice, and the next
# device call through the loader crashes reading 0x1cdc0de:
# https://github.com/KhronosGroup/MoltenVK/issues/2878
# The validation layer knows a device by that same word, so it is not put
# over MoltenVK on its own (see `_driver`).
function _moltenvk_negotiate(version::Ptr{UInt32})::Int32
    (version == C_NULL || unsafe_load(version) < 7) && return -9    # VK_ERROR_INCOMPATIBLE_DRIVER
    negotiate = ccall(MOLTENVK_ENTRY[], Ptr{Cvoid}, (Ptr{Cvoid}, Cstring),
                      C_NULL, "vk_icdNegotiateLoaderICDInterfaceVersion")
    if negotiate != C_NULL
        own = Ref{UInt32}(5)
        result = ccall(negotiate, Int32, (Ptr{UInt32},), own)
        result == 0 || return result
    end
    unsafe_store!(version, UInt32(7))
    return 0                                                         # VK_SUCCESS
end

function _moltenvk_get_proc_addr(instance::Ptr{Cvoid}, name::Cstring)::Ptr{Cvoid}
    ccall(:strcmp, Cint, (Cstring, Cstring), name, "vk_icdNegotiateLoaderICDInterfaceVersion") == 0 &&
        return @cfunction(_moltenvk_negotiate, Int32, (Ptr{UInt32},))
    return ccall(MOLTENVK_ENTRY[], Ptr{Cvoid}, (Ptr{Cvoid}, Cstring), instance, name)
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
# - On macOS: MoltenVK on its own, or, with the Vulkan SDK installed, handed
#   to the SDK's loader next to whatever that knows of.
#
# With validation, the validation layer that comes with FrontPane is put over
# whichever it is (see layers.jl), except over MoltenVK on its own, for now
# (see `_moltenvk_negotiate`). Where it is not, the instance is made without
# it, and `_create_instance!` says so, with `_no_validation_reason`.
function _driver(software::Bool, validation::Bool)
    layered = validation && _validation_layer_entry() != C_NULL
    loader = _system_loader_entry()
    if software
        lavapipe = _lavapipe_entry()
        lavapipe == C_NULL && return nothing
        return Driver(layered ? _layered_entry(BELOW_LAVAPIPE) : lavapipe, false, C_NULL, layered)
    end
    @static if Sys.isapple()
        moltenvk = _moltenvk_entry()
        if loader != C_NULL
            shim = moltenvk == C_NULL ? C_NULL :
                   @cfunction(_moltenvk_get_proc_addr, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring))
            return Driver(layered ? _layered_entry(BELOW_LOADER) : loader, true, shim, layered)
        end
        moltenvk == C_NULL && return nothing
        return Driver(moltenvk, false, C_NULL, false)
    else
        loader == C_NULL && return nothing
        return Driver(layered ? _layered_entry(BELOW_LOADER) : loader, true, C_NULL, layered)
    end
end

# Why an instance that was to be validated is not, when `_driver` left the layer out.
function _no_validation_reason()
    problem = _validation_layer_problem()
    problem == "" || return "the Vulkan validation layer that comes with FrontPane cannot be used: " * problem
    return "the Vulkan validation layer is not used with MoltenVK, the driver for Apple GPUs, on its own " *
           "(https://github.com/KhronosGroup/MoltenVK/issues/2878). A window opened with " *
           "`software = true` is validated"
end

# Why there is no instance, when `_driver` found nothing.
_no_driver_reason(software::Bool) =
    software ? "Lavapipe, the software renderer that comes with FrontPane, could not be loaded" :
    Sys.isapple() ? "MoltenVK, which comes with FrontPane, could not be loaded" :
    "this system has no Vulkan loader (" * join(SYSTEM_LOADER_NAMES, ", ") * "), which comes with a GPU driver"
