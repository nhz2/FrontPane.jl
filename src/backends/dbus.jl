# Settings of the desktop that no Wayland protocol carries, such as the
# double-click time, are read from the XDG desktop portal
# (`org.freedesktop.portal.Settings`) over the D-Bus session bus. This is just
# enough of D-Bus for that: connecting, signing in, and calling the portal's
# `Read`, whose answer is a variant (in a variant, from most portals) that
# holds the setting. Each read makes a connection of its own and closes it.
#
# It is not platform code: the task that opens a window calls it holding no
# lock (see `_desktop_double_click`). It waits for the bus with `poll`, which
# blocks that task's thread, for a few milliseconds, and for at most
# `PORTAL_TIMEOUT_NS` in all.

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
    # an abstract name starts with a zero byte and has none at its end.
    name = abstract ? vcat(0x00, path) : vcat(path, 0x00)
    length(name) <= 108 || return Cint(-1)
    address = zeros(UInt8, 110)
    address[1:2] .= reinterpret(UInt8, [UInt16(1)])         # AF_UNIX
    address[3:2+length(name)] .= name
    # SOCK_STREAM, close-on-exec and non-blocking.
    socket = ccall(:socket, Cint, (Cint, Cint, Cint), 1, 1 | 0o2000000 | 0o4000, 0)
    socket < 0 && return Cint(-1)
    if ccall(:connect, Cint, (Cint, Ptr{UInt8}, UInt32), socket, address, 2 + length(name)) != 0
        ccall(:close, Cint, (Cint,), socket)
        return Cint(-1)
    end
    return socket
end

# Wait until `socket` can be read (`events` 1, POLLIN) or written (4, POLLOUT),
# until `deadline` at most. Whether it can.
function _dbus_wait(socket::Cint, events::Int16, deadline::UInt64)
    now = time_ns()
    now >= deadline && return false
    fds = Ref((socket, events, Int16(0)))
    milliseconds = cld(deadline - now, 1_000_000) % Cint
    return (@ccall gc_safe = true poll(fds::Ptr{Cvoid}, 1::Culong, milliseconds::Cint)::Cint) > 0
end

function _dbus_send(socket::Cint, bytes::Vector{UInt8}, deadline::UInt64)
    sent = 0
    while sent < length(bytes)
        _dbus_wait(socket, Int16(4), deadline) || return false
        # MSG_NOSIGNAL: a bus that has gone is an error here, not a SIGPIPE.
        count = ccall(:send, Cssize_t, (Cint, Ptr{UInt8}, Csize_t, Cint),
                      socket, pointer(bytes, sent + 1), length(bytes) - sent, 0x4000)
        count <= 0 && return false
        sent += count
    end
    return true
end

# Append what can be read from `socket` to `bytes`, waiting for it until
# `deadline` at most. Whether there was something.
function _dbus_receive!(bytes::Vector{UInt8}, socket::Cint, deadline::UInt64)
    _dbus_wait(socket, Int16(1), deadline) || return false
    buffer = zeros(UInt8, 4096)
    count = ccall(:recv, Cssize_t, (Cint, Ptr{UInt8}, Csize_t, Cint), socket, buffer, length(buffer), 0)
    count <= 0 && return false
    append!(bytes, view(buffer, 1:count))
    return true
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

# A method call whose arguments are strings.
function _dbus_method_call(serial::UInt32, path::String, interface::String, member::String,
                           destination::String, arguments::String...)
    body = UInt8[]
    foreach(argument -> _dbus_string!(body, argument), arguments)
    # The fields start at 16, a multiple of 8, so they are aligned in a vector of their own.
    fields = UInt8[]
    _dbus_field!(fields, 1, 'o', path)
    _dbus_field!(fields, 2, 's', interface)
    _dbus_field!(fields, 3, 's', member)
    _dbus_field!(fields, 6, 's', destination)
    isempty(arguments) || _dbus_field!(fields, 8, 'g', "s"^length(arguments))
    message = UInt8[UInt8('l'), 1, 0, 1]
    _dbus_uint32!(message, length(body))
    _dbus_uint32!(message, serial)
    _dbus_uint32!(message, length(fields))
    append!(message, fields)
    _dbus_align!(message, 8)
    return append!(message, body)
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
