# Just enough XML to read Vulkan's registry: elements, their attributes, and
# the text between them, in order. The registry declares C types as text with
# elements in it (`const <type>char</type>* <name>pName</name>`), so the order
# of the two matters.

struct XElement
    tag::String
    attributes::Dict{String,String}
    children::Vector{Union{XElement,String}}
end

function _xml_decode(text::AbstractString)
    occursin('&', text) || return String(text)
    return replace(text, "&lt;" => "<", "&gt;" => ">", "&quot;" => "\"", "&apos;" => "'", "&amp;" => "&")
end

const XML_ATTRIBUTE = r"([A-Za-z_][\w:.-]*)\s*=\s*\"([^\"]*)\""

function parse_xml(text::String)
    root = XElement("#document", Dict{String,String}(), Union{XElement,String}[])
    stack = XElement[root]
    i, n = 1, ncodeunits(text)
    while i <= n
        open = findnext('<', text, i)
        if open === nothing
            break
        end
        if open > i
            piece = SubString(text, i, prevind(text, open))
            isempty(strip(piece)) || push!(last(stack).children, _xml_decode(piece))
        end
        if startswith(SubString(text, open), "<!--")
            i = last(findnext("-->", text, open)) + 1
        elseif startswith(SubString(text, open), "<?")
            i = last(findnext("?>", text, open)) + 1
        elseif startswith(SubString(text, open), "<!")
            i = findnext('>', text, open) + 1
        elseif startswith(SubString(text, open), "</")
            close = findnext('>', text, open)
            pop!(stack)
            i = close + 1
        else
            # The end of the tag: the first `>` outside quotes.
            j, quoted = open + 1, false
            while true
                c = text[j]
                c == '"' && (quoted = !quoted)
                c == '>' && !quoted && break
                j = nextind(text, j)
            end
            inside = SubString(text, open + 1, prevind(text, j))
            empty = endswith(inside, "/")
            empty && (inside = SubString(inside, 1, prevind(inside, lastindex(inside))))
            name_end = something(findfirst(isspace, inside), lastindex(inside) + 1)
            tag = String(SubString(inside, 1, prevind(inside, name_end)))
            attributes = Dict{String,String}()
            for m in eachmatch(XML_ATTRIBUTE, inside)
                attributes[m.captures[1]] = _xml_decode(m.captures[2])
            end
            element = XElement(tag, attributes, Union{XElement,String}[])
            push!(last(stack).children, element)
            empty || push!(stack, element)
            i = j + 1
        end
    end
    return root
end

elements(e::XElement) = (c for c in e.children if c isa XElement)
elements(e::XElement, tag::String) = (c for c in e.children if c isa XElement && c.tag == tag)
first_element(e::XElement, tag::String) = first(elements(e, tag))
attribute(e::XElement, name::String, default = nothing) = get(e.attributes, name, default)

# All the text in an element, its children's included.
function text(e::XElement)
    io = IOBuffer()
    _text!(io, e)
    return String(take!(io))
end
_text!(io::IO, s::String) = print(io, s)
_text!(io::IO, e::XElement) = foreach(c -> _text!(io, c), e.children)
