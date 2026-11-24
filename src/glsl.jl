# Shaders written in GLSL, compiled to SPIR-V when the code that uses them is
# compiled: while a package precompiles, or when a script is loaded. A program
# needs neither a shader compiler nor shader files when it runs, and an error
# in a shader is reported where it is written.

const SHADER_STAGES = ("vert", "frag", "comp", "geom", "tesc", "tese")

"""
    glsl"..."stage

GLSL source, compiled to SPIR-V where it is written, for [`GPUPipeline`](@ref),
or for the `pCode` of a `VkShaderModuleCreateInfo`.
`stage` is the kind of shader: `vert`, `frag`, `comp`, `geom`, `tesc` or `tese`.
The result is a `Vector{UInt32}`, the same one each time the code runs. The
source is taken as it is written, with no escapes or interpolation, so it is
usually a triple-quoted string; error messages count lines from its first.

```julia
const FRAGMENT_SHADER = glsl\"""
    #version 450
    layout(location = 0) in vec3 in_color;
    layout(location = 0) out vec4 out_color;
    void main() { out_color = vec4(in_color, 1.0); }
    \"""frag
```

For a shader in a file of its own, see [`@glsl_file`](@ref).
"""
macro glsl_str(source::String, stage::String = "")
    origin = "$(something(__source__.file, :none)):$(__source__.line)"
    stage in SHADER_STAGES || throw(ArgumentError(
        "glsl\"...\" at $origin needs a stage after the closing quote, one of $(join(SHADER_STAGES, ", ")); " *
        "for example glsl\"...\"vert"))
    return mktempdir() do directory
        file = joinpath(directory, "shader.$stage")
        write(file, source)
        # Its line numbers count from the first line of the string.
        _compile_glsl(file, "glsl\"...\"$stage at $origin"; rename = file => "line")
    end
end

"""
    @glsl_file "path/name.stage"

The GLSL file at `path`, relative to the file that uses the macro, compiled to
SPIR-V where it is used, for [`GPUPipeline`](@ref). The extension says the kind
of shader: `.vert`, `.frag`, `.comp`, `.geom`, `.tesc` or `.tese`. A package
that uses it is precompiled again when the file changes.

```julia
const VERTEX_SHADER = @glsl_file "shaders/cube.vert"
```

For a shader written in the Julia file itself, see [`@glsl_str`](@ref).
"""
macro glsl_file(path::String)
    directory = __source__.file === nothing ? pwd() : dirname(String(__source__.file))
    file = abspath(directory, path)
    stage = lstrip(last(splitext(file)), '.')
    stage in SHADER_STAGES || throw(ArgumentError(
        "@glsl_file \"$path\": the extension must say the kind of shader, one of " *
        join(("." * stage for stage in SHADER_STAGES), ", ")))
    isfile(file) || throw(ArgumentError("@glsl_file \"$path\": there is no file $file"))
    include_dependency(file)
    return _compile_glsl(file, file)
end

function _compile_glsl(file::String, origin::String; rename::Union{Nothing,Pair} = nothing)
    output = tempname() * ".spv"
    messages = IOBuffer()
    try
        command = `$(glslang_jll.glslangValidator()) -V --quiet -o $output $file`
        process = run(pipeline(ignorestatus(command); stdout = messages, stderr = messages))
        if !success(process)
            text = String(take!(messages))
            error("the GLSL in $origin does not compile:\n", rename === nothing ? text : replace(text, rename))
        end
        return collect(reinterpret(UInt32, read(output)))
    finally
        rm(output; force = true)
    end
end
