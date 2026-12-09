# A pure-Julia sixel encoder meant for animation. The palette is fitted once and then reused, so
# encoding a frame only maps pixels to palette entries and packs them, using all threads. A fixed
# palette also keeps colors from flickering between frames.

module JuliaSixel

export SixelPalette, JuliaSixelEncoder

using ..SixelInterface
using ImageCore
using Base.Threads: @spawn, nthreads

# Colors are fitted and looked up on a grid in gamma (square root) space, which gives dark tones
# more palette entries than a linear grid would.
const LUTN = 64

"""
    SixelPalette(samples; ncolors=256, fixed=())

Fit a sixel palette of at most `ncolors` (up to 256) colors to `samples`, which is either one
image (an array of colors or numbers) or a collection of images, for example a few frames of an
animation. Colors listed in `fixed` are always included; when there are `ncolors` of them, they
are the whole palette. `iterations` sets how many k-means rounds refine the other colors.

Use it with [`JuliaSixelEncoder`](@ref) to encode many images with the same palette.
"""
struct SixelPalette
    percent::Vector{NTuple{3,Int}}   # as sent to the terminal
    lut::Vector{UInt8}               # gamma-space grid cell to palette index
    defs::Vector{UInt8}              # the palette's color definitions in sixel
end
Base.length(p::SixelPalette) = length(p.percent)

SixelPalette(img::AbstractArray{<:Union{Colorant,Real}}; kwargs...) = SixelPalette((img,); kwargs...)

function SixelPalette(samples; ncolors::Integer=256, fixed=(), iterations::Integer=15)
    1 <= ncolors <= 256 || throw(ArgumentError("`ncolors` must be between 1 and 256, got $ncolors"))
    fixedpts = NTuple{3,Float32}[_gamma(c) for c in fixed]
    length(fixedpts) <= ncolors || throw(ArgumentError("more `fixed` colors than `ncolors`"))

    hist = zeros(Float32, LUTN^3)
    for img in samples
        step = max(1, length(img) ÷ 300_000)
        # A stride that shares a large factor with the column height would skip most rows.
        while gcd(step, size(img, 1)) > 4
            step += 1
        end
        for i in firstindex(img):step:lastindex(img)
            g = _gamma(img[i]) .* (LUTN - 1)
            hist[_cell(round.(g)...)] += 1f0
        end
    end
    cells = findall(>(0f0), hist)
    isempty(cells) && isempty(fixedpts) && throw(ArgumentError("`samples` contains no pixels"))
    pts = [_cellcolor(i) for i in cells]
    # Flatten the weights so small but important features (lights, highlights) still get entries.
    wts = sqrt.(hist[cells])

    k = ncolors - length(fixedpts)
    centers = k == 0 ? NTuple{3,Float32}[] : length(pts) <= k ? pts : _kmeans(pts, wts, k, iterations)

    # Sixel colors are whole percentages, so close colors can round to the same entry.
    percent = unique!(map(c -> round.(Int, c .^ 2 .* 100), vcat(fixedpts, centers)))
    colors = map(p -> Float32.(sqrt.(p ./ 100)), percent)
    lut = Vector{UInt8}(undef, LUTN^3)
    _tforeach(LUTN^3) do w, nw
        for i in w:nw:LUTN^3
            @inbounds lut[i] = _nearest(colors, _cellcolor(i)) - 1
        end
    end
    defs = UInt8[]
    for (i, p) in enumerate(percent)
        append!(defs, "#$(i - 1);2;$(p[1]);$(p[2]);$(p[3])")
    end
    return SixelPalette(percent, lut, defs)
end

# Integers are 0-255 gray levels, as in the libsixel encoder.
@inline _gamma(c::Integer) = _gamma(Gray{Float32}(c / 255f0))
@inline _gamma(c::Bool) = _gamma(Gray{Float32}(c))
@inline _gamma(c::Real) = _gamma(Gray{Float32}(c))
@inline function _gamma(c::Colorant)
    rgb = convert(RGB{Float32}, color(c))
    return (_unit(red(rgb)), _unit(green(rgb)), _unit(blue(rgb)))
end
# Square root of a channel clamped to 0..1; NaN maps to 0.
@inline _unit(v::Float32) = ifelse(v > 0f0, sqrt(min(v, 1f0)), 0f0)

@inline _cell(r, g, b) = 1 + unsafe_trunc(Int, r) + LUTN * (unsafe_trunc(Int, g) + LUTN * unsafe_trunc(Int, b))
@inline _cellcolor(i) =
    (Float32((i - 1) % LUTN), Float32((i - 1) ÷ LUTN % LUTN), Float32((i - 1) ÷ LUTN^2)) ./ Float32(LUTN - 1)

@inline function _nearest(centers, p)
    best = 1; bd = Inf32
    @inbounds for j in eachindex(centers)
        c = centers[j]
        d = (c[1] - p[1])^2 + (c[2] - p[2])^2 + (c[3] - p[3])^2
        if d < bd
            bd = d; best = j
        end
    end
    return best
end

# Weighted k-means, seeded deterministically by spreading picks over the cumulative weight.
function _kmeans(pts, wts, k, iterations)
    cw = cumsum(wts)
    pick(x) = pts[min(length(pts), searchsortedfirst(cw, x * cw[end]))]
    centers = [pick((j - 0.5) / k) for j in 1:k]
    assign = zeros(Int, length(pts))
    for it in 1:iterations
        _tforeach(length(pts)) do w, nw
            for i in w:nw:length(pts)
                @inbounds assign[i] = _nearest(centers, pts[i])
            end
        end
        acc = zeros(Float64, 4, k)
        for i in eachindex(pts)
            a = assign[i]; p = pts[i]; wt = wts[i]
            acc[1, a] += wt * p[1]; acc[2, a] += wt * p[2]; acc[3, a] += wt * p[3]; acc[4, a] += wt
        end
        for j in 1:k
            # An empty cluster moves to a new spot rather than going to waste.
            centers[j] = acc[4, j] > 0 ? Float32.((acc[1, j], acc[2, j], acc[3, j]) ./ acc[4, j]) :
                         pick(mod(j * 0.618 + it * 0.31, 1.0))
        end
    end
    return centers
end

# Runs f(w, nw) for w in 1:nw on separate tasks, nw being at most the thread count.
function _tforeach(f, n)
    nw = max(1, min(nthreads(), n))
    if nw == 1
        f(1, 1)
    else
        @sync for w in 1:nw
            @spawn f(w, nw)
        end
    end
    return nothing
end

"""
    JuliaSixelEncoder(palette::SixelPalette; dither=true)

A pure-Julia sixel encoder that maps every image to the same `palette`, with optional ordered
dithering. It is much faster than the default libsixel encoder, which fits a new palette to every
image, and suits animation where the colors are known ahead of time.

The encoder keeps scratch buffers between calls, so one encoder must not be used from several
tasks at once.

# Examples

```julia
frames = [render(t) for t in 0:0.1:10]
enc = Sixel.JuliaSixelEncoder(Sixel.SixelPalette(frames[1:10:end]))
for frame in frames
    sixel_encode(frame, enc)
end
```
"""
mutable struct JuliaSixelEncoder <: AbstractSixelEncoder
    palette::SixelPalette
    dither::Bool
    idx::Matrix{UInt8}
    bands::Vector{Vector{UInt8}}
    bits::Vector{Matrix{UInt8}}   # per worker: sixel bits per (color, column)
    span::Vector{Matrix{Int}}     # per worker: first and last column used per color
    used::Vector{Vector{Int}}
    buf::Vector{UInt8}
end

JuliaSixelEncoder(palette::SixelPalette; dither::Bool=true) =
    JuliaSixelEncoder(palette, dither, zeros(UInt8, 0, 0), Vector{UInt8}[], Matrix{UInt8}[],
                      Matrix{Int}[], Vector{Int}[], UInt8[])

const BAYER4 = Float32[0 8 2 10; 12 4 14 6; 3 11 1 9; 15 7 13 5] ./ 16f0

function (enc::JuliaSixelEncoder)(io::IO, img::AbstractMatrix)
    H, W = size(img)
    _resize!(enc, H, W)
    pal = enc.palette
    idx, lut = enc.idx, pal.lut
    amp = enc.dither ? 1.6f0 : 0f0
    _tforeach(W) do w, nw
        for x in w:nw:W
            @inbounds for y in 1:H
                c = img[y, x]
                d = 0.5f0 + amp * (BAYER4[(y & 3) + 1, (x & 3) + 1] - 0.47f0)
                g = _gamma(c)
                s = Float32(LUTN - 1)
                idx[y, x] = lut[_cell(clamp(g[1] * s + d, 0f0, s), clamp(g[2] * s + d, 0f0, s),
                                      clamp(g[3] * s + d, 0f0, s))]
            end
        end
    end
    nb = length(enc.bands)
    _tforeach(nb) do w, nw
        for b in w:nw:nb
            _encode_band!(enc, b, w, H, W)
        end
    end

    buf = enc.buf
    empty!(buf)
    append!(buf, "\ePq\"1;1;$W;$H")
    append!(buf, pal.defs)
    for band in enc.bands
        append!(buf, band)
    end
    append!(buf, "\e\\")
    write(io, buf)
    return nothing
end

function _resize!(enc::JuliaSixelEncoder, H, W)
    size(enc.idx) == (H, W) || (enc.idx = zeros(UInt8, H, W))
    nb = cld(H, 6)
    while length(enc.bands) < nb
        push!(enc.bands, UInt8[])
    end
    resize!(enc.bands, nb)
    nw = max(1, min(nthreads(), nb))
    if length(enc.bits) != nw || (nw > 0 && size(enc.bits[1], 2) != W)
        enc.bits = [zeros(UInt8, 256, W) for _ in 1:nw]
        enc.span = [zeros(Int, 2, 256) for _ in 1:nw]
        enc.used = [Int[] for _ in 1:nw]
    end
    return enc
end

@inline function _append_int!(out::Vector{UInt8}, n::Int)
    n >= 10 && _append_int!(out, n ÷ 10)
    push!(out, UInt8('0') + UInt8(n % 10))
end

@inline function _emit_run!(out::Vector{UInt8}, ch::UInt8, n::Int)
    if n >= 4
        push!(out, UInt8('!')); _append_int!(out, n); push!(out, ch)
    else
        for _ in 1:n
            push!(out, ch)
        end
    end
end

# Encodes one band of 6 rows: one pass per color used in it, each run-length encoded.
function _encode_band!(enc::JuliaSixelEncoder, b::Int, w::Int, H::Int, W::Int)
    out = enc.bands[b]; bits = enc.bits[w]; span = enc.span[w]; used = enc.used[w]
    idx = enc.idx
    empty!(out); empty!(used)
    y0 = 6(b - 1) + 1; y1 = min(H, y0 + 5)
    @inbounds for x in 1:W, y in y0:y1
        c = Int(idx[y, x]) + 1
        if span[1, c] == 0
            push!(used, c); span[1, c] = x
        end
        span[2, c] = x
        bits[c, x] |= 0x01 << (y - y0)
    end
    @inbounds for (j, c) in enumerate(used)
        j > 1 && push!(out, UInt8('$'))
        push!(out, UInt8('#')); _append_int!(out, c - 1)
        xa, xb = span[1, c], span[2, c]
        xa > 1 && _emit_run!(out, 0x3f, xa - 1)
        prev = 0x00; run = 0
        for x in xa:xb
            ch = 0x3f + bits[c, x]; bits[c, x] = 0x00
            if ch == prev
                run += 1
            else
                run > 0 && _emit_run!(out, prev, run)
                prev = ch; run = 1
            end
        end
        _emit_run!(out, prev, run)
        span[1, c] = 0
    end
    b < length(enc.bands) && push!(out, UInt8('-'))
    return out
end

end # module
