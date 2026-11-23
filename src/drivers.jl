# The Vulkan drivers that come with OpenWindows.
#
# - Lavapipe, Mesa's software renderer, is what `software = true` draws with:
#   headless windows, tests and precompile workloads need no GPU.
# - MoltenVK, on macOS, is the driver for Apple GPUs. macOS has none of its own.
#
# Both are artifacts of this package (see Artifacts.toml): the archives that
# the Lavapipe_jll and MoltenVK_jll packages are built from, used here without
# those packages. A driver is handed to the Vulkan loader directly, for the one
# instance that wants it (`VK_LUNARG_direct_driver_loading`). The usual way to
# tell the loader about a driver is an environment variable, which this
# deliberately avoids: it would change the whole process, make the driver
# show up for every other user of Vulkan in it, and only work if it happened
# before the loader first looked.

# The libraries Lavapipe links against have to be loaded before it is.
using Zlib_jll: Zlib_jll
using Zstd_jll: Zstd_jll
using Expat_jll: Expat_jll
using CompilerSupportLibraries_jll: CompilerSupportLibraries_jll
@static if X11_OR_WAYLAND
    using libdrm_jll: libdrm_jll
    using Xorg_libxcb_jll: Xorg_libxcb_jll
    using Xorg_libxshmfence_jll: Xorg_libxshmfence_jll
    using Xorg_libXext_jll: Xorg_libXext_jll
    using Xorg_libXrandr_jll: Xorg_libXrandr_jll
end

# Which artifacts are for this kind of machine is worked out when the package
# is precompiled; where they are is looked up when they are needed, since that
# differs from one machine to the next.
const LAVAPIPE_ARTIFACT, MOLTENVK_ARTIFACT = let toml = joinpath(dirname(@__DIR__), "Artifacts.toml")
    include_dependency(toml)
    (Artifacts.artifact_hash("Lavapipe", toml),
     Sys.isapple() ? Artifacts.artifact_hash("MoltenVK", toml) : nothing)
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
    return
end

# Binary packages of the newer kind only load their library when it is first
# used. Lavapipe uses these libraries without telling Julia, so load them now.
function _load_lavapipe_dependencies()
    @static isdefined(Zlib_jll, :eager_mode) && Zlib_jll.eager_mode()
    @static isdefined(Zstd_jll, :eager_mode) && Zstd_jll.eager_mode()
    @static isdefined(Expat_jll, :eager_mode) && Expat_jll.eager_mode()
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
            LAVAPIPE_ENTRY[] = _load_driver(LAVAPIPE_ARTIFACT, LAVAPIPE_LIBRARY)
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

# Which driver to hand to the loader for a new instance, and whether it is to
# be the only one the instance sees. A null entry means none: use what the
# system has.
function _bundled_driver(software::Bool)
    software && return _lavapipe_entry(), true
    @static if Sys.isapple()
        # Next to whatever the system knows of: a newer MoltenVK from the
        # Vulkan SDK stays usable.
        _moltenvk_entry() == C_NULL && return C_NULL, false
        return @cfunction(_moltenvk_get_proc_addr, Ptr{Cvoid}, (Ptr{Cvoid}, Cstring)), false
    else
        return C_NULL, false
    end
end
