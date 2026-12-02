# Clusters: the characters of a text that are one to the reader, and so one
# to the caret of a text field or a text area. A letter and the combining
# marks on it are drawn in the same place, so a caret between them could not
# be told from one after them, and a selection that ends there would leave
# out marks that it seems to cover. The two characters of a "\r\n" are one
# line break.
#
# What is a cluster is what the layout of the text makes one: `text_pens!`
# tells for each character whether it is `joined` to the one before it. So
# the caret agrees with what is drawn: a mark that the font does not have,
# which is drawn by itself, is a place of its own, as are the characters of
# a sequence that the layout draws one after the other.

# The caret positions on either side of the cluster that the character after
# `position` is in, counted in characters: the last that the caret can be at
# that is not after `position`, and the first that is. `joined` is that of
# the text (see `text_pens!`).
function _cluster_span(joined::Vector{Bool}, position::Int)
    count = length(joined)
    lower = clamp(position, 0, count)
    while 0 < lower < count && joined[lower + 1]
        lower -= 1
    end
    upper = min(lower + 1, count)
    while upper < count && joined[upper + 1]
        upper += 1
    end
    return lower, upper
end

# The caret position whose pen position is nearest to `target`: `positions`
# and `joined` are those of the text (see `text_pens!`).
function _nearest_boundary(positions::Vector{Float64}, joined::Vector{Bool}, target::Real)
    nearest = 1
    for i in 2:length(positions)
        i <= length(joined) && joined[i] && continue        # inside a cluster
        abs(positions[i] - target) < abs(positions[nearest] - target) && (nearest = i)
    end
    return nearest - 1
end

# Whether `character` is part of a word. A combining mark is of the word of
# the letter it is on: marks are what takes no room without being a control
# character.
_in_word(character::Char) =
    isletter(character) || isnumeric(character) || character == '_' ||
    (isvalid(character) && !iscntrl(character) && textwidth(character) == 0)
