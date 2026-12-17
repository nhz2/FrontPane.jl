# Builds the archives of the Vulkan validation layer and of KosmicKrisp that
# FrontPane's Artifacts.toml downloads, from source, with BinaryBuilder. The
# recipes are Vulkan_ValidationLayers/build_tarballs.jl and
# KosmicKrisp/build_tarballs.jl. Run it on Linux x86_64, where BinaryBuilder
# runs, with
#
#     julia --project=vulkan-artifacts vulkan-artifacts/make.jl RECIPE [TRIPLETS]
#
# RECIPE is Vulkan_ValidationLayers or KosmicKrisp; TRIPLETS, such as
# x86_64-linux-gnu,aarch64-apple-darwin, are the machines to build for, all of
# the recipe's if left out. Anything after them is passed to build_tarballs.jl.
#
# Each machine is built in a process of its own, all at once, in
# vulkan-artifacts/build/RECIPE/TRIPLET, with its log in build.log there. The
# processes share the machine's cores: BINARYBUILDER_NPROC, the `nproc` of a
# recipe's script, is set so that there are about twice as many compiler jobs
# as cores in all. Each archive is then copied to vulkan-artifacts/build, under
# the name it has on the release, and what Artifacts.toml needs for every
# archive of the recipe there is printed.
#
# The recipes pin what they are built from: the commits of the sources, and
# the versions of the packages they are built with; the Manifest pins
# BinaryBuilder. With those the same, building the validation layer for
# x86_64-linux-gnu again gave the same archive, byte for byte. Even so, an
# archive on the release is kept as it is, and not built again: see RELEASE.

using Pkg.Artifacts: bind_artifact!
using Base.BinaryPlatforms: Platform
using JSON: JSON
using SHA: sha256
using Tar: Tar
using p7zip_jll: p7zip

# The release that the archives are put on. An archive on it is never
# replaced, since released versions of FrontPane download it: building the
# same version again takes the next build number, which is in the name.
const RELEASE = "https://github.com/nhz2/FrontPane.jl/releases/download/artifacts"
const BUILDS = Dict("Vulkan_ValidationLayers" => 0, "KosmicKrisp" => 0)

const DESCRIPTIONS = Dict(
    "Vulkan_ValidationLayers" => """
        # The Vulkan validation layer (VK_LAYER_KHRONOS_validation) of the Khronos
        # Group, which `validation = true` runs a window under, one archive per kind
        # of machine, built by vulkan-artifacts/make.jl. See src/layers.jl.""",
    "KosmicKrisp" => """
        # KosmicKrisp, Mesa's Vulkan driver for Apple GPUs, built by
        # vulkan-artifacts/make.jl. It is built for Apple silicon only, and needs
        # macOS 26 or later.""",
)

# 7z takes the gzip off; it is given no paths, only stdin and stdout.
unpack_gzip() = pipeline(`$(p7zip()) x -si -so -tgzip`, stderr = devnull)

recipe_cmd(recipe, args) = `$(Base.julia_cmd()) --project=$(@__DIR__) $recipe $args`

# The machines a recipe builds for, unless it is told others.
function recipe_triplets(recipe)
    meta = tempname()
    run(recipe_cmd(recipe, ["--meta-json=$meta"]))
    triplets = JSON.parse(read(meta, String))["platforms"]
    rm(meta)
    return triplets
end

# Build for each machine in a process of its own. One is started once the one
# before it has its sources: they are fetched into the same cache. The rest of
# what they download, Pkg installs under a lock.
function build(name, recipe, triplets, args)
    jobs = max(2, cld(2 * Sys.CPU_THREADS, length(triplets)))
    processes = map(triplets) do triplet
        work = mkpath(joinpath(@__DIR__, "build", name, triplet))
        log = joinpath(work, "build.log")
        @info "Building $name for $triplet, $jobs jobs at a time, log in $log"
        io = open(log, "w")
        cmd = addenv(Cmd(recipe_cmd(recipe, [triplet; "--verbose"; args]); dir = work),
                     "BINARYBUILDER_NPROC" => string(jobs))
        process = run(pipeline(cmd; stdout = io, stderr = io); wait = false)
        # Pkg resolves the dependencies once the sources are checked out.
        while process_running(process) && !occursin("Resolving package versions", read(log, String))
            sleep(1)
        end
        return (; triplet, process, io, log)
    end
    failed = String[]
    for (; triplet, process, io, log) in processes
        wait(process)
        close(io)
        if success(process)
            @info "Built $name for $triplet"
        else
            push!(failed, triplet)
            @error "The build of $name for $triplet failed: see $log"
        end
    end
    isempty(failed) || error("the builds for $(join(failed, ", ")) failed")
end

function main(args)
    isempty(args) && error("which recipe? Vulkan_ValidationLayers or KosmicKrisp")
    name, args = args[1], args[2:end]
    haskey(BUILDS, name) || error("no recipe $name")
    recipe = joinpath(@__DIR__, name, "build_tarballs.jl")
    triplets = if !isempty(args) && !startswith(args[1], "--")
        split(popfirst!(args), ',')
    else
        recipe_triplets(recipe)
    end
    build(name, recipe, triplets, args)

    # What BinaryBuilder made, for every machine built for so far, by its
    # names: NAME.vVERSION.TRIPLET.tar.gz. Its -logs archives are left out.
    toml = tempname()
    for triplet in readdir(joinpath(@__DIR__, "build", name))
        products = joinpath(@__DIR__, "build", name, triplet, "products")
        isdir(products) || continue
        for file in readdir(products)
            m = match(r"^([^.]+)\.v(\d+\.\d+\.\d+)\.(.+)\.tar\.gz$", file)
            (m === nothing || m[1] != name) && continue
            _, version, triplet = m.captures
            gzip = read(joinpath(products, file))
            archive = joinpath(@__DIR__, "build", "$name-$version-$(BUILDS[name])-$triplet.tar.gz")
            write(archive, gzip)
            @info "Wrote $archive, $(length(gzip)) bytes"
            tree = Tar.tree_hash(pipeline(IOBuffer(gzip), unpack_gzip()))
            bind_artifact!(toml, name, Base.SHA1(tree);
                           platform = parse(Platform, triplet), force = true,
                           download_info = [("$RELEASE/$(basename(archive))", bytes2hex(sha256(gzip)))])
        end
    end
    println()
    println(DESCRIPTIONS[name])
    print(read(toml, String))
    rm(toml)
end

main(ARGS)
