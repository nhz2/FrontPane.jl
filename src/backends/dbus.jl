# What a Linux desktop offers apart from its window system comes from the XDG
# desktop portal, over the D-Bus session bus: settings that no Wayland
# protocol carries, such as the double-click time
# (`org.freedesktop.portal.Settings`), and the file dialog
# (`org.freedesktop.portal.FileChooser`). This is just enough of D-Bus for
# those: connecting, signing in, calling a method, and reading its answer or
# a signal. Each use makes a connection of its own and closes it.
#
# None of it is platform code. A setting is read by the task that opens a
# window, holding no lock (see `_desktop_double_click`): it waits for the bus
# with `poll`, which blocks that task's thread, for a few milliseconds, and
# for at most `PORTAL_TIMEOUT_NS` in all. A file dialog is open for as long as
# the user likes, so a task of its own talks to the bus for it, and waits as
# tasks do, holding up nothing (see "The file dialog" below).

# A portal that does not answer within this, as one that is starting may not,
# is not waited for.
const PORTAL_TIMEOUT_NS = 1_000_000_000

# The setting `key` of `namespace`, if it is an integer; `nothing` if it is
# not, or cannot be read.
function _portal_integer(namespace::String, key::String)
    deadline = time_ns() + PORTAL_TIMEOUT_NS
    socket = _dbus_connect()
    socket < 0 && return nothing
    try
        _dbus_sign_in(socket, deadline) || return nothing
        # The first message on a connection must be `Hello`, but the call
        # need not wait for its answer.
        messages = Vector{UInt8}(codeunits("BEGIN\r\n"))
        append!(messages, _dbus_method_call(UInt32(1), "/org/freedesktop/DBus", "org.freedesktop.DBus",
                                            "Hello", "org.freedesktop.DBus"))
        append!(messages, _dbus_method_call(UInt32(2), "/org/freedesktop/portal/desktop",
                                            "org.freedesktop.portal.Settings", "Read",
                                            "org.freedesktop.portal.Desktop", namespace, key))
        _dbus_send(socket, messages, deadline) || return nothing
        return _dbus_integer_reply(socket, UInt32(2), deadline)
    finally
        ccall(:close, Cint, (Cint,), socket)
    end
end

# A socket connected to the session bus, or -1. The bus's address is in
# DBUS_SESSION_BUS_ADDRESS, as `unix:path=...` or `unix:abstract=...`, with
# alternatives separated by `;`; without it, the bus is `$XDG_RUNTIME_DIR/bus`.
function _dbus_connect()
    address = get(ENV, "DBUS_SESSION_BUS_ADDRESS", "")
    if isempty(address)
        runtime = get(ENV, "XDG_RUNTIME_DIR", "")
        isempty(runtime) && return Cint(-1)
        address = "unix:path=$runtime/bus"
    end
    for entry in eachsplit(address, ';')
        startswith(entry, "unix:") || continue
        for pair in eachsplit(chopprefix(entry, "unix:"), ',')
            parts = split(pair, '='; limit = 2)
            (length(parts) == 2 && parts[1] in ("path", "abstract")) || continue
            socket = _dbus_connect_unix(_dbus_unescape(parts[2]), parts[1] == "abstract")
            socket >= 0 && return socket
        end
    end
    return Cint(-1)
end

# Values in D-Bus addresses may have bytes escaped as `%` and two hex digits.
function _dbus_unescape(value::AbstractString)
    bytes = UInt8[]
    units = codeunits(value)
    i = 1
    while i <= length(units)
        if units[i] == UInt8('%') && i + 2 <= length(units)
            byte = tryparse(UInt8, String(units[i+1:i+2]); base = 16)
            if byte !== nothing
                push!(bytes, byte)
                i += 3
                continue
            end
        end
        push!(bytes, units[i])
        i += 1
    end
    return bytes
end

function _dbus_connect_unix(path::Vector{UInt8}, abstract::Bool)
    # struct sockaddr_un { sa_family_t sun_family; char sun_path[108]; };
    # A path ends with a zero byte, counted in the length; an abstract name
    # starts with one, and is exactly as long as the length says.
    used = length(path) + 1                                 # of sun_path
    used <= 108 || return Cint(-1)
    address = zeros(UInt8, 110)
    address[1:2] .= reinterpret(UInt8, [UInt16(1)])         # AF_UNIX
    copyto!(address, abstract ? 4 : 3, path, 1, length(path))
    # SOCK_STREAM, close-on-exec and non-blocking.
    socket = ccall(:socket, Cint, (Cint, Cint, Cint), 1, 1 | 0o2000000 | 0o4000, 0)
    socket < 0 && return Cint(-1)
    if ccall(:connect, Cint, (Cint, Ptr{UInt8}, UInt32), socket, address, 2 + used) != 0
        ccall(:close, Cint, (Cint,), socket)
        return Cint(-1)
    end
    return socket
end

# Wait until `socket` can be read (`events` 1, POLLIN) or written (4, POLLOUT),
# until `deadline` at most. Whether it can.
function _dbus_wait(socket::Cint, events::Int16, deadline::UInt64)
    # A wait that a signal cut short (EINTR) is taken up again, a few times:
    # what `poll` failed of is not looked at, as `errno` may not be what it
    # left by the time a call that lets the garbage collector run returns.
    for _ in 1:16
        now = time_ns()
        now >= deadline && return false
        fds = Ref((socket, events, Int16(0)))
        milliseconds = cld(deadline - now, 1_000_000) % Cint
        ready = @ccall gc_safe = true poll(fds::Ptr{Cvoid}, 1::Culong, milliseconds::Cint)::Cint
        ready >= 0 && return ready > 0
    end
    return false
end

# Whether a `send` or `recv` that failed is to be tried again: a signal cut
# it short, or there was nothing to do after all.
_dbus_again() = (code = Libc.errno(); code == Libc.EINTR || code == Libc.EAGAIN)

function _dbus_send(socket::Cint, bytes::Vector{UInt8}, deadline::UInt64)
    sent = 0
    while sent < length(bytes)
        _dbus_wait(socket, Int16(4), deadline) || return false
        # MSG_NOSIGNAL: a bus that has gone is an error here, not a SIGPIPE.
        count = ccall(:send, Cssize_t, (Cint, Ptr{UInt8}, Csize_t, Cint),
                      socket, pointer(bytes, sent + 1), length(bytes) - sent, 0x4000)
        if count > 0
            sent += count
        elseif count == 0 || !_dbus_again()
            return false
        end
    end
    return true
end

# Append what can be read from `socket` to `bytes`, waiting for it until
# `deadline` at most. Whether there was something.
function _dbus_receive!(bytes::Vector{UInt8}, socket::Cint, deadline::UInt64)
    buffer = zeros(UInt8, 4096)
    while true
        _dbus_wait(socket, Int16(1), deadline) || return false
        count = ccall(:recv, Cssize_t, (Cint, Ptr{UInt8}, Csize_t, Cint), socket, buffer, length(buffer), 0)
        if count > 0
            append!(bytes, view(buffer, 1:count))
            return true
        elseif count == 0 || !_dbus_again()
            return false
        end
    end
end

# Sign in as the user this process runs as: a zero byte, then `AUTH EXTERNAL`
# with the user id in decimal, written in hex. The bus answers `OK <its id>`.
function _dbus_sign_in(socket::Cint, deadline::UInt64)
    uid = ccall(:getuid, UInt32, ())
    _dbus_send(socket, Vector{UInt8}(codeunits("\0AUTH EXTERNAL $(bytes2hex(codeunits(string(uid))))\r\n")),
               deadline) || return false
    answer = UInt8[]
    while !(length(answer) >= 2 && answer[end-1:end] == codeunits("\r\n"))
        length(answer) < 1024 || return false
        _dbus_receive!(answer, socket, deadline) || return false
    end
    return startswith(String(answer), "OK ")
end

# A message is a header, the body padded to 8 bytes from the start, and
# the body. Here, everything is little-endian ('l'). The header: the byte
# order, the kind (1 a method call, 2 its answer, 3 an error, 4 a signal),
# flags, the protocol version (1), the length of the body, a serial number
# (not 0), and an array of fields, each a code and a variant, aligned to 8.
# Values are aligned to their size, from the start of the message.

_dbus_align!(bytes::Vector{UInt8}, size::Int) = (while length(bytes) % size != 0; push!(bytes, 0x00); end; bytes)

function _dbus_uint32!(bytes::Vector{UInt8}, value::Integer)
    _dbus_align!(bytes, 4)
    value = UInt32(value)
    for i in 0:3                        # least significant byte first
        push!(bytes, (value >> 8i) % UInt8)
    end
    return bytes
end

# A string, or object path: its length, the text, and a zero byte.
_dbus_string!(bytes::Vector{UInt8}, text::String) =
    (_dbus_uint32!(bytes, ncodeunits(text)); append!(bytes, codeunits(text)); push!(bytes, 0x00))

# A signature: its length in a byte, the text, and a zero byte.
_dbus_signature!(bytes::Vector{UInt8}, text::String) =
    (push!(bytes, UInt8(ncodeunits(text))); append!(bytes, codeunits(text)); push!(bytes, 0x00))

# A header field, of `code`, whose value is a string or object path.
function _dbus_field!(bytes::Vector{UInt8}, code::Int, type::Char, value::String)
    _dbus_align!(bytes, 8)
    push!(bytes, UInt8(code))
    _dbus_signature!(bytes, string(type))
    type == 'g' ? _dbus_signature!(bytes, value) : _dbus_string!(bytes, value)
    return bytes
end

# A method call with no arguments, or with one or two that are strings.
_dbus_method_call(serial::UInt32, path::String, interface::String, member::String, destination::String) =
    _dbus_message(serial, path, interface, member, destination, "", UInt8[])
_dbus_method_call(serial::UInt32, path::String, interface::String, member::String, destination::String,
                  argument::String) =
    _dbus_message(serial, path, interface, member, destination, "s", _dbus_string!(UInt8[], argument))
_dbus_method_call(serial::UInt32, path::String, interface::String, member::String, destination::String,
                  first::String, second::String) =
    _dbus_message(serial, path, interface, member, destination, "ss",
                  _dbus_string!(_dbus_string!(UInt8[], first), second))

# A method call whose arguments are `body`, of the types `signature` names.
# The body starts at a multiple of 8, so what is aligned in a vector of its
# own is aligned in the message.
function _dbus_message(serial::UInt32, path::String, interface::String, member::String,
                       destination::String, signature::String, body::Vector{UInt8})
    # The fields start at 16, a multiple of 8, so they are aligned in a vector of their own.
    fields = UInt8[]
    _dbus_field!(fields, 1, 'o', path)
    _dbus_field!(fields, 2, 's', interface)
    _dbus_field!(fields, 3, 's', member)
    _dbus_field!(fields, 6, 's', destination)
    isempty(signature) || _dbus_field!(fields, 8, 'g', signature)
    return _dbus_assemble(0x01, serial, fields, body)
end

# The message of `kind` with the header fields `fields` and `body`.
function _dbus_assemble(kind::UInt8, serial::UInt32, fields::Vector{UInt8}, body::Vector{UInt8})
    message = UInt8[UInt8('l'), kind, 0, 1]
    _dbus_uint32!(message, length(body))
    _dbus_uint32!(message, serial)
    _dbus_uint32!(message, length(fields))
    append!(message, fields)
    _dbus_align!(message, 8)
    return append!(message, body)
end

# The answer to the method call numbered `call` that `caller` made: nothing,
# if `error` is "", or the error of that name.
function _dbus_answer(serial::UInt32, call::UInt32, caller::String, error::String)
    fields = UInt8[]
    isempty(error) || _dbus_field!(fields, 4, 's', error)
    _dbus_align!(fields, 8)
    append!(fields, (0x05, 0x01, UInt8('u'), 0x00))     # the call it answers
    _dbus_uint32!(fields, call)
    _dbus_field!(fields, 6, 's', caller)
    return _dbus_assemble(isempty(error) ? 0x02 : 0x03, serial, fields, UInt8[])
end

# Reading what the bus sends, which may be in either byte order: unsigned
# numbers of `size` bytes at `at`, counting from 0.
function _dbus_number(bytes::Vector{UInt8}, at::Int, size::Int, little::Bool)
    value = UInt32(0)
    for i in 0:size-1
        value = value << 8 | bytes[1 + (little ? at + size - 1 - i : at + i)]
    end
    return value
end

# Wait for the answer to the call numbered `serial`, and the integer in it,
# a variant that may be in variants; `nothing` if it is an error, or
# something else, or does not come.
function _dbus_integer_reply(socket::Cint, serial::UInt32, deadline::UInt64)
    bytes = UInt8[]
    while true
        # A whole message: the fixed part of the header, the fields, padding
        # to 8, and the body.
        while length(bytes) < 16
            _dbus_receive!(bytes, socket, deadline) || return nothing
        end
        little = bytes[1] == UInt8('l')
        (little || bytes[1] == UInt8('B')) || return nothing
        body_length = Int(_dbus_number(bytes, 4, 4, little))
        fields_length = Int(_dbus_number(bytes, 12, 4, little))
        body = (16 + fields_length + 7) & ~7
        total = body + body_length
        total <= 1 << 20 || return nothing
        while length(bytes) < total
            _dbus_receive!(bytes, socket, deadline) || return nothing
        end
        kind = bytes[2]
        if (kind == 0x02 || kind == 0x03) && _dbus_reply_serial(bytes, fields_length, little) == serial
            kind == 0x02 || return nothing
            return _dbus_variant_integer(bytes, body, total, little)
        end
        deleteat!(bytes, 1:total)       # something else, such as the answer to `Hello`
    end
end

# The REPLY_SERIAL field (code 5) of the message at the start of `bytes`, or 0.
function _dbus_reply_serial(bytes::Vector{UInt8}, fields_length::Int, little::Bool)
    at = 16
    stop = 16 + fields_length
    while at < stop
        at = (at + 7) & ~7
        at + 2 <= stop || return UInt32(0)
        code = bytes[1+at]
        signature_length = Int(bytes[2+at])
        at += 2
        at + signature_length + 1 <= stop || return UInt32(0)
        type = signature_length == 1 ? Char(bytes[1+at]) : '?'
        at += signature_length + 1
        if type == 'u'                  # REPLY_SERIAL, UNIX_FDS
            at = (at + 3) & ~3
            at + 4 <= stop || return UInt32(0)
            code == 5 && return _dbus_number(bytes, at, 4, little)
            at += 4
        elseif type == 's' || type == 'o'
            at = (at + 3) & ~3
            at + 4 <= stop || return UInt32(0)
            at += 4 + Int(_dbus_number(bytes, at, 4, little)) + 1
        elseif type == 'g'
            at + 1 <= stop || return UInt32(0)
            at += 1 + Int(bytes[1+at]) + 1
        else
            return UInt32(0)
        end
    end
    return UInt32(0)
end

# The integer in the variant at `at`, unwrapping variants in it, or `nothing`.
function _dbus_variant_integer(bytes::Vector{UInt8}, at::Int, stop::Int, little::Bool)
    for _ in 1:8
        at + 1 <= stop || return nothing
        signature_length = Int(bytes[1+at])
        at + 1 + signature_length + 1 <= stop || return nothing
        signature = String(bytes[at+2:at+1+signature_length])
        at += 1 + signature_length + 1
        signature == "v" && continue
        if signature == "i" || signature == "u"
            at = (at + 3) & ~3
            at + 4 <= stop || return nothing
            value = _dbus_number(bytes, at, 4, little)
            return signature == "i" ? Int64(reinterpret(Int32, value)) : Int64(value)
        end
        return nothing
    end
    return nothing
end

# ---------------------------------------------------------------------------
# More of D-Bus, for the file dialog: arguments that are not strings, and
# messages that are read whole, whatever they hold.

# A boolean is a 32-bit number.
_dbus_boolean!(bytes::Vector{UInt8}, value::Bool) = _dbus_uint32!(bytes, value ? 1 : 0)

# An array: the length of its elements in bytes, and the elements, which
# `elements` appends, the first of them aligned to `alignment`.
function _dbus_array!(elements::F, bytes::Vector{UInt8}, alignment::Int) where {F}
    _dbus_uint32!(bytes, 0)
    at = length(bytes) - 3                  # where the length is, to fill in
    _dbus_align!(bytes, alignment)
    start = length(bytes)
    elements(bytes)
    count = UInt32(length(bytes) - start)
    for i in 0:3
        bytes[at+i] = (count >> 8i) % UInt8
    end
    return bytes
end

# An entry of a dictionary of options (`a{sv}`): its name, and the signature
# of its value, which the caller appends.
function _dbus_option!(bytes::Vector{UInt8}, name::String, signature::String)
    _dbus_align!(bytes, 8)
    _dbus_string!(bytes, name)
    return _dbus_signature!(bytes, signature)
end

# What is read from a message, from `at` (counting from 0) up to `stop`.
# Reading past that, or something that is not as it should be, makes it
# `failed`, and what is read from then on means nothing: whoever reads looks
# at `failed` once, at the end.
mutable struct DBusReader
    const bytes::Vector{UInt8}
    at::Int
    const stop::Int
    const little::Bool
    failed::Bool
end

# Where the next `size` bytes aligned to `alignment` start, moving past them;
# -1 if they are not there.
function _dbus_take!(reader::DBusReader, alignment::Int, size::Int)
    at = (reader.at + alignment - 1) & ~(alignment - 1)
    if reader.failed || size < 0 || at + size > reader.stop
        reader.failed = true
        return -1
    end
    reader.at = at + size
    return at
end

function _dbus_read_uint32!(reader::DBusReader)
    at = _dbus_take!(reader, 4, 4)
    return at < 0 ? UInt32(0) : _dbus_number(reader.bytes, at, 4, reader.little)
end

# A string, or an object path.
function _dbus_read_string!(reader::DBusReader)
    length = Int(_dbus_read_uint32!(reader))
    at = _dbus_take!(reader, 1, length + 1)
    return at < 0 ? "" : String(reader.bytes[at+1:at+length])
end

function _dbus_read_signature!(reader::DBusReader)
    at = _dbus_take!(reader, 1, 1)
    at < 0 && return UInt8[]
    length = Int(reader.bytes[at+1])
    at = _dbus_take!(reader, 1, length + 1)
    return at < 0 ? UInt8[] : reader.bytes[at+1:at+length]
end

# The index after the one whole type that starts at `index` in `signature`:
# a letter, an array (`a` and the type of its elements), or a structure or
# dictionary entry in brackets. 0 if there is no whole type there.
function _dbus_type_end(signature::Vector{UInt8}, index::Int)
    index > length(signature) && return 0
    code = signature[index]
    if code == UInt8('a')
        return _dbus_type_end(signature, index + 1)
    elseif code == UInt8('(') || code == UInt8('{')
        closing = code == UInt8('(') ? UInt8(')') : UInt8('}')
        index += 1
        while index <= length(signature) && signature[index] != closing
            index = _dbus_type_end(signature, index)
            index == 0 && return 0
        end
        return index > length(signature) ? 0 : index + 1
    end
    return index + 1
end

# What values of the type that starts with `code` are aligned to.
function _dbus_alignment(code::UInt8)
    letter = Char(code)
    letter in ('y', 'g', 'v') && return 1
    letter in ('n', 'q') && return 2
    letter in ('x', 't', 'd', '(', '{') && return 8
    return 4
end

# Move past the value of the type that starts at `index` in `signature`,
# whatever it is, and return the index after that type.
function _dbus_skip!(reader::DBusReader, signature::Vector{UInt8}, index::Int, depth::Int = 0)
    after = _dbus_type_end(signature, index)
    if after == 0 || depth > 64
        reader.failed = true
        return length(signature) + 1
    end
    letter = Char(signature[index])
    if letter == 'y'
        _dbus_take!(reader, 1, 1)
    elseif letter in ('n', 'q')
        _dbus_take!(reader, 2, 2)
    elseif letter in ('b', 'i', 'u', 'h')
        _dbus_take!(reader, 4, 4)
    elseif letter in ('x', 't', 'd')
        _dbus_take!(reader, 8, 8)
    elseif letter in ('s', 'o')
        _dbus_read_string!(reader)
    elseif letter == 'g'
        _dbus_read_signature!(reader)
    elseif letter == 'v'
        inner = _dbus_read_signature!(reader)
        _dbus_skip!(reader, inner, 1, depth + 1) == length(inner) + 1 || (reader.failed = true)
    elseif letter == 'a'
        size = Int(_dbus_read_uint32!(reader))
        _dbus_take!(reader, _dbus_alignment(signature[index+1]), 0)
        _dbus_take!(reader, 1, size)
    elseif letter == '(' || letter == '{'
        _dbus_take!(reader, 8, 0)
        member = index + 1
        while member < after - 1
            member = _dbus_skip!(reader, signature, member, depth + 1)
        end
    else
        reader.failed = true
    end
    return after
end

# What matters here of a message's header: its kind (1 a method call, 2 its
# answer, 3 an error, 4 a signal), whether a call wants no answer, its number,
# the call it answers, the object, interface and member a signal or call is
# of, the connection that sent it (the bus writes that, so it can be trusted),
# where its body starts and where the message ends.
struct DBusHeader
    kind::UInt8
    no_reply::Bool
    serial::UInt32
    reply_serial::UInt32
    path::String
    interface::String
    member::String
    sender::String
    body::Int
    stop::Int
    little::Bool
end

# How long the message at the start of `bytes` is; 0 if that cannot be told
# yet, and -1 if it is no message.
function _dbus_message_length(bytes::Vector{UInt8})
    length(bytes) < 16 && return 0
    little = bytes[1] == UInt8('l')
    (little || bytes[1] == UInt8('B')) || return -1
    fields_length = Int(_dbus_number(bytes, 12, 4, little))
    total = ((16 + fields_length + 7) & ~7) + Int(_dbus_number(bytes, 4, 4, little))
    return total <= 1 << 24 ? total : -1
end

# The header of the message at the start of `bytes`, all of which is there.
function _dbus_header(bytes::Vector{UInt8})
    little = bytes[1] == UInt8('l')
    fields_length = Int(_dbus_number(bytes, 12, 4, little))
    body = (16 + fields_length + 7) & ~7
    stop = body + Int(_dbus_number(bytes, 4, 4, little))
    reader = DBusReader(bytes, 16, 16 + fields_length, little, false)
    reply_serial, path, interface, member, sender = UInt32(0), "", "", "", ""
    while !reader.failed && reader.at < reader.stop
        _dbus_take!(reader, 8, 0)
        at = _dbus_take!(reader, 1, 1)
        at < 0 && break
        code = bytes[at+1]
        signature = _dbus_read_signature!(reader)
        if code == 5 && signature == codeunits("u")
            reply_serial = _dbus_read_uint32!(reader)
        elseif code == 1 && signature == codeunits("o")
            path = _dbus_read_string!(reader)
        elseif code == 2 && signature == codeunits("s")
            interface = _dbus_read_string!(reader)
        elseif code == 3 && signature == codeunits("s")
            member = _dbus_read_string!(reader)
        elseif code == 7 && signature == codeunits("s")
            sender = _dbus_read_string!(reader)
        else
            _dbus_skip!(reader, signature, 1)
        end
    end
    return DBusHeader(bytes[2], bytes[3] & 0x01 != 0, _dbus_number(bytes, 8, 4, little), reply_serial,
                      path, interface, member, sender, body, stop, little)
end

# Answer the method call `header` is of, as every connection to the bus is to:
# `Ping` with nothing, and anything else by saying there is no such method.
# Unanswered, whoever called (a tool that looks at every connection, say)
# would wait until it gave up.
function _dbus_answer_call(socket::Cint, header::DBusHeader)
    (header.no_reply || isempty(header.sender)) && return true
    ping = header.interface == "org.freedesktop.DBus.Peer" && header.member == "Ping"
    # Its own number: far from those of the calls made here.
    return _dbus_send(socket, _dbus_answer(0x40000000 | (header.serial & 0x0fffffff), header.serial, header.sender,
                                           ping ? "" : "org.freedesktop.DBus.Error.UnknownMethod"),
                      time_ns() + PORTAL_TIMEOUT_NS)
end

# The one string, or object path, that is the body of the message `header`
# is of; "" if it is not.
function _dbus_body_string(bytes::Vector{UInt8}, header::DBusHeader)
    reader = DBusReader(bytes, header.body, min(header.stop, length(bytes)), header.little, false)
    text = _dbus_read_string!(reader)
    return reader.failed ? "" : text
end

# ---------------------------------------------------------------------------
# The file dialog: the portal's `OpenFile` and `SaveFile`.
#
# A call names the window the dialog belongs with, a title, and options, and
# is answered at once with the object path of a "request". The dialog is then
# open, in a process of the desktop's, until the user answers: then the
# request sends the signal `Response`, with 0 and what was chosen (as URIs),
# or with 1 if the user closed the dialog. Calling the request's `Close`
# takes the dialog away.
#
# Each dialog has a connection to the bus and a task of its own, which waits
# for the bus as tasks do (an `FDWatcher`), so no thread is held up, however
# long the dialog is open. Closing the dialog closes that watcher, which ends
# the task's wait with an error, wherever it is.

mutable struct PortalDialog
    const dialog::FileDialog
    const lock::ReentrantLock
    watcher::Union{Nothing,FileWatching.FDWatcher}  # guarded by `lock`: what its task waits on, while there is one
    closed::Bool                # guarded by `lock`: nobody waits for its answer any more
    request::String             # its task's: the portal's request, while the dialog is open
    sender::String              # its task's: the portal's connection, which answered the call; "" before
    const bytes::Vector{UInt8}  # its task's: what the bus has sent and is not taken in yet
end

# Whether `header` is of the `Response` of the dialog's request. Only the
# portal's counts: any connection to the bus can send a signal that looks
# like it, and with it, files that the user did not choose.
_portal_is_response(portal::PortalDialog, header::DBusHeader) =
    header.kind == 0x04 && header.interface == "org.freedesktop.portal.Request" && header.member == "Response" &&
    header.path == portal.request && !isempty(portal.sender) && header.sender == portal.sender

# How long the portal is asked to close a dialog for, until it does: see
# `_portal_close_request!`.
const PORTAL_CLOSE_NS = 3_000_000_000

# The dialogs whose tasks are running, by their numbers.
const PORTAL_DIALOGS = Dict{UInt64,PortalDialog}()
const PORTAL_DIALOGS_LOCK = ReentrantLock()

function _portal_open_file_dialog!(platform::Platform, handle::Ptr{Cvoid}, dialog::FileDialog)
    # The window system says what the portal is to know the window by.
    parent = _request(platform, :dialog_parent; handle).text
    portal = PortalDialog(dialog, ReentrantLock(), nothing, false, "", "", UInt8[])
    @lock PORTAL_DIALOGS_LOCK PORTAL_DIALOGS[dialog.serial] = portal
    Threads.@spawn _portal_dialog_task(portal, parent)
    return
end

function _portal_close_file_dialog!(dialog::FileDialog)
    portal = @lock PORTAL_DIALOGS_LOCK get(PORTAL_DIALOGS, dialog.serial, nothing)
    portal === nothing && return
    @lock portal.lock begin
        portal.closed = true
        watcher = portal.watcher
        watcher === nothing || close(watcher)       # its task stops waiting, and closes the dialog
    end
    return
end

# Close the dialogs that are open, and wait until those that are being closed
# are: a process that ended first would leave them on the screen. That takes
# as long as the portal takes to answer, and `PORTAL_CLOSE_NS` at most.
function _portal_finish_dialogs()
    dialogs = @lock PORTAL_DIALOGS_LOCK collect(values(PORTAL_DIALOGS))
    for portal in dialogs
        _portal_close_file_dialog!(portal.dialog)
    end
    deadline = time_ns() + PORTAL_CLOSE_NS + PORTAL_TIMEOUT_NS
    while time_ns() < deadline && !(@lock PORTAL_DIALOGS_LOCK isempty(PORTAL_DIALOGS))
        sleep(0.005)
    end
    return
end

function _portal_dialog_task(portal::PortalDialog, parent::String)
    socket = _dbus_connect()
    watcher = nothing
    try
        if socket >= 0
            watcher = FileWatching.FDWatcher(RawFD(socket), true, false)
            wanted = @lock portal.lock begin
                portal.closed || (portal.watcher = watcher)
                !portal.closed
            end
            wanted && _portal_ask(portal, socket, watcher, parent)
        end
    catch
        # Closed while it waited, or the bus is gone.
    finally
        closed = @lock portal.lock begin
            portal.watcher = nothing
            portal.closed
        end
        if socket >= 0
            # Closed with the dialog still open: the portal is asked to take
            # it away, before the connection goes.
            if closed && !isempty(portal.request)
                try
                    _portal_close_request!(portal, socket)
                catch
                end
            end
            # The watcher first: the descriptor may be given to someone else once it is closed.
            watcher === nothing || close(watcher)
            ccall(:close, Cint, (Cint,), socket)
        end
        @lock PORTAL_DIALOGS_LOCK delete!(PORTAL_DIALOGS, portal.dialog.serial)
    end
    return
end

# Ask the portal to close the dialog of `portal.request`, and again until it
# says it has. The portal passes `Close` on to the program that shows the
# dialog, which knows the request only once it has made the dialog (some
# milliseconds, on a desktop that has shown one before): sooner than that it
# answers that there is no such request, the portal answers the same, and
# the dialog would stay open with nothing left to close it. So the answer is
# waited for, with the connection kept: when the connection goes instead,
# the portal asks the same once, and hears no answer.
function _portal_close_request!(portal::PortalDialog, socket::Cint)
    bytes = portal.bytes
    deadline = time_ns() + PORTAL_CLOSE_NS
    serial = UInt32(16)                 # above the serials of `_portal_ask`
    pause = 0.01
    while true
        _dbus_send(socket, _dbus_method_call(serial, portal.request, "org.freedesktop.portal.Request", "Close",
                                             "org.freedesktop.portal.Desktop"),
                   min(deadline, time_ns() + PORTAL_TIMEOUT_NS)) || return
        answer = 0x00
        while answer == 0x00
            total = _dbus_message_length(bytes)
            total < 0 && return
            if total == 0 || length(bytes) < total
                _dbus_await!(bytes, socket, deadline) || return
                continue
            end
            header = _dbus_header(bytes)
            if (header.kind == 0x02 || header.kind == 0x03) && header.reply_serial == serial
                answer = header.kind
            elseif _portal_is_response(portal, header)
                return                  # the user was faster
            elseif header.kind == 0x01
                _dbus_answer_call(socket, header) || return
            end
            deleteat!(bytes, 1:header.stop)
        end
        answer == 0x02 && return        # it is closed
        time_ns() + round(UInt64, pause * 1e9) < deadline || return
        sleep(pause)
        pause = min(2pause, 0.1)
        serial += UInt32(1)
    end
end

# Wait, as a task does, until the bus has sent something or it is `deadline`,
# and append what it sent to `bytes`. `false` if nothing came, or the bus has
# closed the connection. It looks every few milliseconds, which is good
# enough for the moment a dialog is closed in, and needs no timer with a
# function of its own, as `FileWatching.poll_fd` does: that cannot be compiled
# by `juliac --trim`.
function _dbus_await!(bytes::Vector{UInt8}, socket::Cint, deadline::UInt64)
    fds = Ref((socket, Int16(1), Int16(0)))             # POLLIN
    while ccall(:poll, Cint, (Ptr{Cvoid}, Culong, Cint), fds, 1, 0) <= 0
        time_ns() < deadline || return false
        sleep(0.002)
    end
    return _dbus_receive!(bytes, socket)
end

# Wait, as a task does, until the bus has sent something, and append it to
# `bytes`. `false` once the bus has closed the connection. Throws when
# `watcher` is closed.
function _dbus_await!(bytes::Vector{UInt8}, socket::Cint, watcher::FileWatching.FDWatcher)
    wait(watcher)
    return _dbus_receive!(bytes, socket)
end

# Append what the bus has sent to `bytes`. `false` once the bus has closed
# the connection.
function _dbus_receive!(bytes::Vector{UInt8}, socket::Cint)
    buffer = Vector{UInt8}(undef, 4096)
    while true
        count = ccall(:recv, Cssize_t, (Cint, Ptr{UInt8}, Csize_t, Cint), socket, buffer, length(buffer), 0)
        if count > 0
            append!(bytes, view(buffer, 1:count))
            count < length(buffer) && return true
        elseif count == 0
            return false
        else
            code = Libc.errno()
            code == Libc.EINTR && continue
            return code == Libc.EAGAIN          # that was all, for now
        end
    end
end

# Wait until the message at the start of `bytes` is all there, and return
# its header; `nothing` if none comes. A method call is answered, and is not
# one of those returned.
function _dbus_await_message!(bytes::Vector{UInt8}, socket::Cint, watcher::FileWatching.FDWatcher)
    while true
        total = _dbus_message_length(bytes)
        total < 0 && return nothing
        if total == 0 || length(bytes) < total
            _dbus_await!(bytes, socket, watcher) || return nothing
            continue
        end
        header = _dbus_header(bytes)
        header.kind == 0x01 || return header
        _dbus_answer_call(socket, header) || return nothing
        deleteat!(bytes, 1:total)
    end
end

# Text as D-Bus takes it: valid UTF-8 with no zero in it. Other text is left out.
_dbus_text(text::String) = isvalid(text) && !('\0' in text) ? text : ""

# The call that opens the dialog `options` describes for the window `parent`,
# whose request is to be named with `token`.
function _portal_file_chooser_call(serial::UInt32, parent::String, token::String, options::FileDialogOptions)
    body = UInt8[]
    _dbus_string!(body, parent)
    _dbus_string!(body, _dbus_text(options.title))
    _dbus_array!(body, 8) do entries
        _dbus_option!(entries, "handle_token", "s")
        _dbus_string!(entries, token)
        # The window stays usable while the dialog is open: things are
        # dropped on it and typed into it meanwhile.
        _dbus_option!(entries, "modal", "b")
        _dbus_boolean!(entries, false)
        if options.save
            if !isempty(_dbus_text(options.name))
                _dbus_option!(entries, "current_name", "s")
                _dbus_string!(entries, options.name)
            end
        else
            _dbus_option!(entries, "multiple", "b")
            _dbus_boolean!(entries, options.multiple)
            _dbus_option!(entries, "directory", "b")
            _dbus_boolean!(entries, options.folders)
        end
        # A path is bytes, with a zero at the end.
        if !isempty(options.folder) && !('\0' in options.folder)
            _dbus_option!(entries, "current_folder", "ay")
            _dbus_array!(entries, 1) do path
                append!(path, codeunits(options.folder))
                push!(path, 0x00)
            end
        end
        # Kinds of file, each a name and its patterns, each of those a 0
        # (for a pattern, rather than a MIME type) and the pattern.
        kinds = filter(kind -> !isempty(kind.second), options.filters)
        if !isempty(kinds) && !options.folders
            _dbus_option!(entries, "filters", "a(sa(us))")
            _dbus_array!(entries, 8) do list
                for (name, patterns) in kinds
                    _dbus_align!(list, 8)
                    _dbus_string!(list, _dbus_text(name))
                    _dbus_array!(list, 8) do globs
                        for pattern in patterns
                            _dbus_align!(globs, 8)
                            _dbus_uint32!(globs, 0)
                            _dbus_string!(globs, _dbus_text(pattern))
                        end
                    end
                end
            end
        end
    end
    return _dbus_message(serial, "/org/freedesktop/portal/desktop", "org.freedesktop.portal.FileChooser",
                         options.save ? "SaveFile" : "OpenFile", "org.freedesktop.portal.Desktop", "ssa{sv}", body)
end

# What a `Response` signal says: its number (0 chosen, 1 closed by the user,
# 2 ended otherwise) and the URIs chosen; `nothing` if it cannot be read.
function _portal_response(bytes::Vector{UInt8}, header::DBusHeader)
    reader = DBusReader(bytes, header.body, min(header.stop, length(bytes)), header.little, false)
    code = _dbus_read_uint32!(reader)
    uris = String[]
    # The results: a dictionary, of which only "uris" matters here.
    size = Int(_dbus_read_uint32!(reader))
    _dbus_take!(reader, 8, 0)
    stop = reader.at + size
    while !reader.failed && reader.at < stop
        _dbus_take!(reader, 8, 0)
        name = _dbus_read_string!(reader)
        signature = _dbus_read_signature!(reader)
        if name == "uris" && signature == codeunits("as")
            last = Int(_dbus_read_uint32!(reader)) + reader.at
            while !reader.failed && reader.at < last
                push!(uris, _dbus_read_string!(reader))
            end
        else
            _dbus_skip!(reader, signature, 1) == length(signature) + 1 || (reader.failed = true)
        end
    end
    return reader.failed ? nothing : (code, uris)
end

_dbus_match_response(serial::UInt32, request::String) =
    _dbus_method_call(serial, "/org/freedesktop/DBus", "org.freedesktop.DBus", "AddMatch", "org.freedesktop.DBus",
                      "type='signal',sender='org.freedesktop.portal.Desktop'," *
                      "interface='org.freedesktop.portal.Request',member='Response',path='$request'")

# The whole conversation for one dialog, from connecting to its answer.
# Returns early wherever something is not as expected: there is then no
# dialog, or no answer from it. Throws when the dialog is closed meanwhile.
function _portal_ask(portal::PortalDialog, socket::Cint, watcher::FileWatching.FDWatcher, parent::String)
    dialog = portal.dialog
    send(bytes::Vector{UInt8}) = _dbus_send(socket, bytes, time_ns() + PORTAL_TIMEOUT_NS)
    # Sign in, as `_dbus_sign_in` does, but waiting as a task does.
    uid = ccall(:getuid, UInt32, ())
    send(Vector{UInt8}(codeunits("\0AUTH EXTERNAL $(bytes2hex(codeunits(string(uid))))\r\n"))) || return
    bytes = portal.bytes
    while !(length(bytes) >= 2 && bytes[end-1] == UInt8('\r') && bytes[end] == UInt8('\n'))
        length(bytes) < 1024 || return
        _dbus_await!(bytes, socket, watcher) || return
    end
    startswith(String(copy(bytes)), "OK ") || return
    empty!(bytes)

    # `Hello` is answered with the name the bus gives this connection, which
    # the portal names the request after: knowing the request's path before
    # asking, its `Response` can be listened for before it can come.
    messages = Vector{UInt8}(codeunits("BEGIN\r\n"))
    append!(messages, _dbus_method_call(UInt32(1), "/org/freedesktop/DBus", "org.freedesktop.DBus",
                                        "Hello", "org.freedesktop.DBus"))
    send(messages) || return
    name = ""
    while isempty(name)
        header = _dbus_await_message!(bytes, socket, watcher)
        header === nothing && return
        if (header.kind == 0x02 || header.kind == 0x03) && header.reply_serial == 1
            name = header.kind == 0x02 ? _dbus_body_string(bytes, header) : ""
            isempty(name) && return
        end
        deleteat!(bytes, 1:header.stop)
    end
    token = "frontpane_" * string(dialog.serial) * "_" * string(rand(UInt32); base = 16)
    request = "/org/freedesktop/portal/desktop/request/" * replace(chopprefix(name, ":"), '.' => '_') * "/" * token
    messages = _dbus_match_response(UInt32(2), request)
    append!(messages, _portal_file_chooser_call(UInt32(3), parent, token, dialog.options))
    portal.request = request
    send(messages) || return

    while true
        header = _dbus_await_message!(bytes, socket, watcher)
        header === nothing && return
        if (header.kind == 0x02 || header.kind == 0x03) && header.reply_serial == 3
            # An error: there is no file dialog to be had.
            header.kind == 0x02 || (portal.request = ""; return)
            # The bus only lets the answer through from whom was called: that
            # is the portal, and its signals are known by it from here on.
            portal.sender = header.sender
            # A portal from before requests could be named says here what it
            # called this one.
            named = _dbus_body_string(bytes, header)
            if !isempty(named) && named != portal.request
                portal.request = named
                send(_dbus_match_response(UInt32(4), named)) || return
            end
        elseif _portal_is_response(portal, header)
            portal.request = ""             # the dialog is gone: there is nothing left to close
            response = _portal_response(bytes, header)
            response === nothing && return
            code, uris = response
            if code == 0
                # What is not a local file cannot be opened as one: chosen
                # alone, it is as if nothing was.
                paths = String[]
                for uri in uris
                    path = _path_from_file_uri(uri)
                    path === nothing || push!(paths, path)
                end
                _answer_file_dialog!(dialog.inbox, dialog.serial, paths)
            elseif code == 1
                _answer_file_dialog!(dialog.inbox, dialog.serial, String[])
            end
            return
        end
        deleteat!(bytes, 1:header.stop)
    end
end
