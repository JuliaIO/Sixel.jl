@testset "JuliaSixelEncoder" begin
    @testset "round trip" begin
        for img in (
            repeat(distinguishable_colors(10), inner=(10, )),
            repeat(distinguishable_colors(10), inner=(10, 50)),
            repeat(distinguishable_colors(5), inner=(20, 50, 3)),
            testimage("mandril_color"),
        )
            enc = Sixel.JuliaSixelEncoder(Sixel.SixelPalette(img))
            io = IOBuffer()
            sixel_encode(io, img, enc)
            data = take!(io)
            h, w = size(img, 1), prod(size(img)[2:end])
            @test startswith(String(copy(data)), "\ePq\"1;1;$w;$h") && endswith(String(copy(data)), "\e\\")
            readback = reshape(sixel_decode(eltype(img), data), size(img))
            @test assess_psnr(img, readback) > 30
        end
    end

    @testset "exact colors, transpose and resizing" begin
        img = repeat(RGB{N0f8}[RGB(1, 0, 0) RGB(0, 0, 1) RGB(0, 1, 0); RGB(1, 1, 1) RGB(0, 0, 0) RGB(1, 1, 0)], inner=(7, 5))
        enc = Sixel.JuliaSixelEncoder(Sixel.SixelPalette(img); dither=false)
        io = IOBuffer()
        sixel_encode(io, img, enc)
        @test sixel_decode(take!(io)) == img
        # The same encoder handles a different shape on the next call
        sixel_encode(io, img, enc; transpose=true)
        @test sixel_decode(take!(io)) == permutedims(img)
    end

    @testset "integer images are 0-255 gray, like the libsixel encoder" begin
        img = repeat(UInt8[0 64 128 255], inner=(6, 6))
        io = IOBuffer()
        sixel_encode(io, img, Sixel.JuliaSixelEncoder(Sixel.SixelPalette(img); dither=false))
        readback = Float64.(gray.(sixel_decode(Gray{N0f8}, take!(io))))
        @test maximum(abs.(readback .- img ./ 255)) < 0.02
    end

    @testset "palette" begin
        img = repeat(distinguishable_colors(20), inner=(5, 8))
        pal = Sixel.SixelPalette([img, img[1:20, 1:3]]; ncolors=8, fixed=[RGB(1, 0, 0)])
        @test length(pal) == 8
        @test (100, 0, 0) in pal.percent
        # All colors given up front
        pal = Sixel.SixelPalette(img; ncolors=2, fixed=[RGB(0, 0, 0), RGB(1, 1, 1)])
        @test pal.percent == [(0, 0, 0), (100, 100, 100)]
        # NaN pixels are drawn black rather than reaching outside the lookup table
        nanimg = fill(RGB{Float32}(NaN32, 0.5, 1), 6, 6)
        io = IOBuffer()
        sixel_encode(io, nanimg, Sixel.JuliaSixelEncoder(Sixel.SixelPalette(nanimg)))
        @test size(sixel_decode(take!(io))) == (6, 6)
        @test_throws ArgumentError Sixel.SixelPalette(RGB{N0f8}[])
        @test_throws ArgumentError Sixel.SixelPalette(img; ncolors=0)
        @test_throws ArgumentError Sixel.SixelPalette(img; ncolors=1, fixed=[RGB(1, 0, 0), RGB(0, 1, 0)])
        @test_throws MethodError sixel_encode(IOBuffer(), img, Sixel.JuliaSixelEncoder(pal); bogus=1)
    end
end
