// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The channels' tool (Develop/Channels.swift): what each move gives, on the photosites and on the finished picture, over
// a background and over nothing; its stored form; and its words. The server's pass is held to by DevelopReferenceTests.

import ColorScience
@testable import Develop
import Foundation
import Testing

struct ChannelsTests {
    static let camera = CameraColor(
        asShotMul: [2.1, 1, 1.6],
        calibrations: [.init(temperatureK: 6504, xyzToCamera: [[0.9, -0.3, -0.1], [-0.4, 1.2, 0.2], [-0.05, 0.2, 0.6]])])

    static func swapped(_ stage: ChannelStage = .picture) -> Channels {
        var c = Channels()
        c.trade(.red, .blue)
        c.stage = stage
        return c
    }

    static func near(_ a: RGB, _ b: RGB, _ e: Double = 1e-9) -> Bool { max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z)) < e }

    @Test("At rest there is nothing to do, and a background alone shows nowhere")
    func rest() {
        var r = EditRecipe()
        r.channels = Channels()
        #expect(DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true).finish == nil)
        r.channels?.fill = false
        #expect(DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true).finish == nil)
        #expect(r.channels?.isTransparent == false && r.channels?.isAtRest == false)
    }

    @Test("Red and blue in each other's place on the finished picture: sRGB's own values change places, and twice is none")
    func picture() throws {
        var r = EditRecipe()
        r.channels = Self.swapped()
        let p = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: false)
        let finish = try #require(p.finish)
        #expect(p.sites == nil)
        // The picture arrives in the display's space (Display P3); the swap is of sRGB's values.
        #expect(finish.toSRGB.maxDifference(to: DisplayMatrices.rec2020ToSRGB * DisplayMatrices.p3ToRec2020) < 1e-12)
        let c = finish.fromSRGB * RGB(0.7, 0.4, 0.1)
        let once = finish.apply(c, p)
        #expect(Self.near(finish.toSRGB * once.colour, RGB(0.1, 0.4, 0.7), 1e-6) && once.opacity == 1)
        #expect(Self.near(finish.apply(once.colour, p).colour, c, 1e-6))
    }

    @Test("A block turned off gives nothing wherever it stands")
    func off() throws {
        var r = EditRecipe()
        var c = Self.swapped()
        c.toggle(.red)
        r.channels = c
        let p = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: false)
        let finish = try #require(p.finish)
        let out = finish.apply(finish.fromSRGB * RGB(0.7, 0.4, 0.1), p).colour
        // Blue would have shown red.
        #expect(Self.near(finish.toSRGB * out, RGB(0.1, 0.4, 0), 1e-4))
        c.toggle(.red)
        #expect(c == Self.swapped())
    }

    @Test("On the photosites the camera's own red and blue change places")
    func photosites() throws {
        var r = EditRecipe()
        r.whiteBalance = WhiteBalance(temperature: 4800, tint: 8)
        r.channels = Self.swapped(.photosites)
        let p = DevelopParameters(r, asShot: Self.camera.asShot, headroom: 1, isRAW: true, sensor: Self.camera)
        let sites = try #require(p.sites)
        #expect(p.finish?.swaps == false)
        // A sensor's values through the decoder's working image and the white balance, and the same with red and blue
        // exchanged once balanced.
        let mul = Self.camera.resolved(white: r.whiteBalance!.chromaticity).mul
        func working(_ balanced: RGB) -> RGB { p.whiteBalance * (Self.camera.proxyMatrix(developed: true) * (balanced / mul)) }
        let balanced = RGB(0.32, 0.21, 0.08)
        #expect(Self.near(sites.colour(working(balanced)), working(RGB(0.08, 0.21, 0.32)), 1e-9))
        #expect(abs(sites.opacity(working(balanced)) - 1) < 1e-9)
    }

    @Test("Without the camera, and on a developed file, the finished picture's channels change places instead")
    func noPhotosites() {
        var r = EditRecipe()
        r.channels = Self.swapped(.photosites)
        for p in [DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true),
                  DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: false, sensor: Self.camera)] {
            #expect(p.sites == nil && p.finish?.swaps == true)
        }
    }

    @Test("Where alpha is off the background shows; with no fill the picture is transparent, or black where it can't be")
    func background() throws {
        var c = Channels()
        c.toggle(.alpha)
        c.background = Backdrop(hue: 250, saturation: 80, luminance: 40)
        func out(_ c: Channels, opaque: Bool) throws -> (colour: RGB, opacity: Double) {
            var r = EditRecipe()
            r.channels = c
            let p = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: false, opaque: opaque)
            return try #require(p.finish).apply(RGB(0.5, 0.5, 0.5), p)
        }
        let blue = try out(c, opaque: false)
        let want = c.background.srgb
        let toSRGB = ChannelFinish(c, stage: .picture, opaque: false).toSRGB
        #expect(blue.opacity == 1 && Self.near(toSRGB * blue.colour, SRGB.decode(want), 1e-6) && want.z > want.x)
        c.fill = false
        #expect(c.isTransparent)
        #expect(try out(c, opaque: false).opacity == 0)
        let black = try out(c, opaque: true)
        #expect(black.opacity == 1 && Self.near(black.colour, .zero, 1e-9))
    }

    @Test("A colour in alpha's column makes the photo as opaque as that colour is bright, and fills its own")
    func opacity() throws {
        var c = Channels()
        c.trade(.alpha, .red)
        c.fill = false
        var r = EditRecipe()
        r.channels = c
        let p = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: false, opaque: false)
        let finish = try #require(p.finish)
        let out = finish.apply(finish.fromSRGB * RGB(0.2, 0.4, 0.6), p)
        #expect(abs(out.opacity - SRGB.encode(0.2)) < 1e-9)
        #expect(Self.near(finish.toSRGB * out.colour, RGB(1, 0.4, 0.6), 1e-6))
    }

    @Test("The sRGB matrices are the server's for each display: the identity on sRGB, the constant on Rec. 2020")
    func displays() {
        let c = Self.swapped()
        #expect(ChannelFinish(c, stage: .picture, opaque: true, display: .srgb).toSRGB == Matrix3.identity)
        #expect(ChannelFinish(c, stage: .picture, opaque: true, display: .srgb).fromSRGB == Matrix3.identity)
        let wide = ChannelFinish(c, stage: .picture, opaque: true, display: .rec2020)
        #expect(wide.toSRGB == DisplayMatrices.rec2020ToSRGB && wide.fromSRGB == DisplayMatrices.sRGBToRec2020)
        let p3 = ChannelFinish(c, stage: .picture, opaque: true, display: .displayP3)
        #expect((p3.toSRGB * p3.fromSRGB).maxDifference(to: .identity) < 1e-12)
    }

    @Test("A background colour picked while Luminance is at black or white is seen, and the slider still reaches both")
    func picked() {
        let black = Backdrop()
        // The app's wheel sets the hue, then the saturation, each over the last.
        let turned = Backdrop(hue: 140, saturation: 0, luminance: 0).picked(over: black)
        #expect(turned.luminance == 0)
        let green = Backdrop(hue: 140, saturation: 60, luminance: 0).picked(over: turned)
        #expect(green.luminance == 50 && green.srgb.y > green.srgb.x + 0.1)
        #expect(Backdrop(hue: 30, saturation: 60, luminance: 100).picked(over: Backdrop(luminance: 100)).luminance == 50)
        // A chosen luminance is kept, and the slider taken to an end stays there.
        #expect(Backdrop(hue: 10, saturation: 60, luminance: 20).picked(over: Backdrop(hue: 140, saturation: 60, luminance: 20)).luminance == 20)
        #expect(Backdrop(hue: 140, saturation: 60, luminance: 0).picked(over: green).luminance == 0)
        #expect(Backdrop(hue: 0, saturation: 0, luminance: 0).picked(over: Backdrop(hue: 140, saturation: 60, luminance: 0)).luminance == 0)
    }

    @Test("Stored and read back; what is absent is at rest")
    func stored() throws {
        var r = EditRecipe()
        r.channels = Self.swapped(.photosites)
        r.channels?.toggle(.green)
        r.channels?.fill = false
        #expect(try EditRecipe.decoded(r.encoded()) == r)
        let read = try JSONDecoder().decode(Channels.self, from: Data(#"{"red":"blue","blue":"red"}"#.utf8))
        #expect(read == Self.swapped() && read.fill)
    }

    @Test("The words are the web's, and a section takes the tool whole")
    func words() {
        var c = Self.swapped()
        #expect(c.sentence == ["Red shows blue", "Blue shows red"])
        c.toggle(.green)
        #expect(c.sentence == ["Green off", "Red shows blue", "Blue shows red"])
        var (from, into) = (EditRecipe(), EditRecipe())
        from.channels = c
        EditSection.channels.take(from: from, into: &into)
        #expect(into.channels == c)
    }
}
