@testset "JuliaSixelEncoder" begin
    @testset "round trip" begin
        for img in (
            repeat(Gray.(0:0.1:0.9), inner=(10, 50)),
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

    @testset "palette" begin
        img = testimage("mandril_color")
        pal = Sixel.SixelPalette([img, img[1:100, 1:100]]; ncolors=8, fixed=[RGB(1, 0, 0)])
        @test length(pal) == 8
        @test (1f0, 0f0, 0f0) in pal.colors
        @test_throws ArgumentError Sixel.SixelPalette(img; ncolors=0)
        @test_throws ArgumentError Sixel.SixelPalette(img; ncolors=1, fixed=[RGB(1, 0, 0), RGB(0, 1, 0)])
    end
end
