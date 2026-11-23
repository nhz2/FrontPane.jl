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
@static if Sys.islinux() || Sys.isbsd()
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

# Which driver to hand to the loader for a new instance, and whether it is to
# be the only one the instance sees. A null entry means none: use what the
# system has.
function _bundled_driver(software::Bool)
    software && return _lavapipe_entry(), true
    @static if Sys.isapple()
        # Next to whatever the system knows of: a newer MoltenVK from the
        # Vulkan SDK stays usable.
        return _moltenvk_entry(), false
    else
        return C_NULL, false
    end
end
