# Makes the font archives that FrontPane's Artifacts.toml downloads: the few
# files FrontPane uses out of each font release, unchanged, in a gzipped tar
# file. Each release is downloaded and checked against its sha256 first. Run
# it with
#
#     julia --project=font-artifacts font-artifacts/make.jl
#
# The archives are written to font-artifacts/build, and what Artifacts.toml
# needs for them is printed. Tar.create writes the same bytes every time, and
# the time 7z puts in the gzip header is set to zero, so running it again makes
# the same archives.

using Downloads: download
using SHA: sha256
using Tar: Tar
using p7zip_jll: p7zip

# The release that the archives are put on. An archive on it is never
# replaced, since released versions of FrontPane download it: packing the same
# font version differently takes the next build number, which ends the name.
const RELEASE = "https://github.com/nhz2/FrontPane.jl/releases/download/artifacts"

const FONTS = [
    (name = "JuliaMono", version = "0.63.2", build = 0,
     url = "https://github.com/cormullion/juliamono/releases/download/v0.63.2/JuliaMono-ttf.tar.gz",
     format = "gzip",
     sha256 = "be6517295198ec5c92bdbaad42f4f6f8d83f921d80512b79f54fe036add95c0c",
     files = ["LICENSE", "JuliaMono-Regular.ttf"]),
    (name = "DejaVu", version = "2.37", build = 0,
     url = "https://github.com/dejavu-fonts/dejavu-fonts/releases/download/version_2_37/dejavu-fonts-ttf-2.37.tar.bz2",
     format = "bzip2",
     sha256 = "fa9ca4d13871dd122f61258a80d01751d603b4d3ee14095d65453b4e846e17d7",
     files = ["dejavu-fonts-ttf-2.37/LICENSE", "dejavu-fonts-ttf-2.37/ttf/DejaVuSans.ttf"]),
]

file_sha256(path) = bytes2hex(open(sha256, path))

# 7z is given no paths, only stdin and stdout: it reads options anywhere in its
# arguments and expands * and ? in archive names itself.
unpack(format) = pipeline(`$(p7zip()) x -si -so -t$format`, stderr = devnull)
pack() = pipeline(`$(p7zip()) a -tgzip -mx9 -si -so -an`, stderr = devnull)

function make_archive(font, build)
    release = take!(download(font.url, IOBuffer()))
    got = bytes2hex(sha256(release))
    got == font.sha256 || error("$(font.url) has sha256 $got, not $(font.sha256)")

    # 7z takes the gzip or bzip2 off; Tar takes only the files wanted out.
    files = mktempdir()
    wanted(h) = h.path in font.files
    Tar.extract(wanted, pipeline(IOBuffer(release), unpack(font.format)), files)
    for file in font.files
        isfile(joinpath(files, file)) || error("$(font.url) has no file $file")
    end

    tar = take!(Tar.create(files, IOBuffer()))
    gzip = read(pipeline(IOBuffer(tar), pack()))
    gzip[5:8] .= 0x00  # MTIME: zero is no time
    archive = joinpath(build, "$(font.name)-$(font.version)-$(font.build).tar.gz")
    write(archive, gzip)

    # The tree hash of what Pkg unpacks, read back from the archive.
    tree = Tar.tree_hash(pipeline(IOBuffer(gzip), unpack("gzip")))
    tree == Tar.tree_hash(IOBuffer(tar)) ||
        error("$archive does not unpack to what was put in it")

    print("""
        # $(font.name) $(font.version), the files $(join(font.files, ", ")) of
        # $(font.url)
        # (sha256 $(font.sha256)), unchanged:
        """)
    print("""
        [$(font.name)]
        git-tree-sha1 = "$tree"

            [[$(font.name).download]]
            sha256 = "$(bytes2hex(sha256(gzip)))"
            url = "$RELEASE/$(basename(archive))"

        """)
    rm(files, recursive = true)
    return archive
end

function main()
    build = mkpath(joinpath(@__DIR__, "build"))
    for font in FONTS
        archive = make_archive(font, build)
        @info "Wrote $archive, $(filesize(archive)) bytes"
    end
end

main()
