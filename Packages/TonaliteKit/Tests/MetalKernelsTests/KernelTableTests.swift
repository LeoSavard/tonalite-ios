// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The kernels' table (Kernels/kernels.json, written by tonality-editor's tonality-capture-msl) read by the Swift
// model, and the develop kernel's entry (S-44) against the generated uniform structs (DevelopUniforms.swift): the
// bindings the phone binds, each struct's size and every field's offset. Plain Swift: these run on Linux too, where
// the kernels themselves cannot be compiled (RawIngestTests runs them on a Mac).

import DevelopUniforms
import Foundation
import MetalKernels
import Testing

@Suite("The kernels' table")
struct KernelTableTests {
    static let table = KernelTable.shipped
    static let known: Set<String> = ["uniform", "texture", "storage_texture", "storage", "sampler"]

    @Test("The shipped table reads: the camera's 57 kernels, the ingest's three (P-23) and the develop, every binding of a kind the runner knows")
    func reads() throws {
        let t = Self.table
        #expect(t.kernels.count == 61)
        #expect(t.kernels["develop"] != nil)
        // The three the server's generator writes since its 05ad480 (P-23): the proxy's reduction and X-Trans binning.
        for name in ["ingest_downsample", "ingest_resample", "xtrans_bin"] {
            let k = try #require(t.kernels[name], "\(name)")
            #expect(k.entry.hasPrefix("ingest/") && k.workgroupSize == [16, 16, 1], "\(name)")
            #expect(k.bindings.first { $0.kind == "uniform" }?.type == "IngestParams", "\(name)")
        }
        for (name, k) in t.kernels {
            #expect(k.workgroupSize.count == 3, "\(name)")
            for b in k.bindings {
                #expect(Self.known.contains(b.kind), "\(name): binding \(b.binding) is \(b.kind)")
            }
            // The camera's and the ingest's kernels keep their entries: one bind group, plain 2D textures, no samplers
            // but the resample's bilinear one.
            if name != "develop" {
                #expect(k.bindings.allSatisfy { $0.bindGroup == 0 && $0.dimension == nil && ($0.kind != "sampler" || name == "ingest_resample") }, "\(name)")
            }
        }
    }

    @Test("The develop's entry is the fragment pass's bindings, in three groups, at the slots the phone binds")
    func develop() throws {
        let k = try #require(Self.table.kernels["develop"])
        #expect(k.entry == "client/develop.wgsl")
        #expect(k.function == "develop")
        #expect(k.workgroupSize == [16, 16, 1])
        #expect(k.threadgroupMemory.isEmpty)
        #expect(k.bindings.count == 8 + 11 + 1)
        func at(_ group: Int, _ binding: Int) throws -> KernelTable.Binding {
            try #require(k.bindings.first { $0.bindGroup == group && $0.binding == binding }, "binding \(group)/\(binding)")
        }
        let p = try at(0, 0)
        #expect(p.kind == "uniform" && p.type == "DevelopParams" && p.slot == 0 && p.size == DevelopParams.byteSize)
        let m = try at(1, 0)
        #expect(m.kind == "uniform" && m.type == "MaskParams" && m.slot == 1 && m.size == MaskParams.byteSize)
        let textures: [(Int, Int, String, Int, String?)] = [
            (0, 1, "source_tex", 0, nil), (0, 2, "tone_lut", 1, "1d"), (0, 3, "mono_lut", 2, "3d"), (0, 4, "maps", 3, "2d_array"),
            (0, 5, "density_map", 4, nil), (0, 6, "slide_exposures", 5, "3d"), (0, 7, "slide_responses", 6, "3d"),
            (1, 2, "mask0", 7, nil), (1, 3, "mask1", 8, nil), (1, 4, "mask2", 9, nil), (1, 5, "mask3", 10, nil),
            (1, 6, "mask4", 11, nil), (1, 7, "mask5", 12, nil), (1, 8, "mask6", 13, nil), (1, 9, "mask7", 14, nil),
            (1, 10, "layer_curves_tex", 15, nil),
        ]
        for (g, b, name, slot, dimension) in textures {
            let t = try at(g, b)
            #expect(t.kind == "texture" && t.name == name && t.slot == slot && t.dimension == dimension, "\(name)")
        }
        let s = try at(1, 1)
        #expect(s.kind == "sampler" && s.name == "mask_sampler" && s.slot == 0)
        let out = try at(2, 0)
        #expect(out.kind == "storage_texture" && out.name == "developed_tex" && out.slot == 16)
        #expect(out.format == "Rgba16Float" && out.writes == true)
        // The textures' slots are each kernel binding's own, none shared.
        let slots = k.bindings.filter { $0.kind == "texture" || $0.kind == "storage_texture" }.map(\.slot)
        #expect(Set(slots).count == slots.count && slots.sorted() == Array(0...16))
    }

    @Test("The generated structs are the table's uniforms: their sizes, and every field at naga's offset",
          arguments: [
              ("DevelopParams", DevelopParams.byteSize, DevelopParams.layout),
              ("MaskLayer", MaskLayer.byteSize, MaskLayer.layout),
              ("MaskParams", MaskParams.byteSize, MaskParams.layout),
          ])
    func uniforms(_ generated: (String, Int, [(name: String, offset: Int, size: Int)])) throws {
        let (name, size, layout) = generated
        let u = try #require(Self.table.uniforms[name], "\(name)")
        #expect(u.size == size)
        let fields = u.fields.sorted { $0.offset < $1.offset }
        let read: [String] = fields.map { $0.name }
        let generated: [String] = layout.map { $0.name }
        #expect(read == generated, "\(name): \(read) against \(generated)")
        for (f, l) in zip(fields, layout) {
            let same = f.name == l.name && f.offset == l.offset && f.size == l.size
            #expect(same, "\(name).\(l.name): \(f.offset), \(f.size) against \(l.offset), \(l.size)")
            // A field is a scalar's, or a struct's (the mask layers), never neither.
            let isScalar = f.scalar != nil, isStruct = f.`struct` != nil
            #expect(isScalar != isStruct, "\(name).\(f.name)")
        }
        if name == "MaskParams" {
            let layers = try #require(fields.first { $0.name == "layers" })
            #expect(layers.`struct` == "MaskLayer")
            #expect(layers.count == 8)
            #expect(layers.size == 8 * MaskLayer.byteSize)
        }
    }

    @Test("The generated structs encode where the table says: a field set alone lands at its offset")
    func encodes() {
        var p = DevelopParams()
        p.pipeline = SIMD4(1, 2, 3, 4)
        p.camToWork = [SIMD3(1, 2, 3), SIMD3(4, 5, 6), SIMD3(7, 8, 9)]
        let bytes = p.bytes
        #expect(bytes.count == DevelopParams.byteSize)
        func float(_ at: Int) -> Float { bytes[at..<at + 4].withUnsafeBytes { $0.loadUnaligned(as: Float.self) } }
        #expect(float(592) == 1 && float(604) == 4)
        // A matrix's columns are 16 bytes apart, the fourth lane left zero.
        #expect(float(16) == 1 && float(24) == 3 && float(28) == 0 && float(32) == 4 && float(48) == 7)
        var m = MaskParams()
        m.count = 3
        m.layers[2].gain = SIMD4(9, 0, 0, 0)
        let mb = m.bytes
        #expect(mb.count == MaskParams.byteSize)
        #expect(mb[16] == 3 && mb[32 + 2 * MaskLayer.byteSize..<32 + 2 * MaskLayer.byteSize + 4].withUnsafeBytes { $0.loadUnaligned(as: Float.self) } == 9)
    }

    @Test("A binding of a kind the runner does not know is read, not a crash: the kernel that has it is refused alone")
    func unknownKind() throws {
        let json = """
        {"kernels": {"odd": {"entry": "x.wgsl", "function": "f", "workgroupSize": [8, 8, 1], "threadgroupMemory": [],
         "bindings": [{"binding": 0, "kind": "acceleration_structure", "slot": 0}]}}, "uniforms": {}}
        """
        let t = try JSONDecoder().decode(KernelTable.self, from: Data(json.utf8))
        #expect(t.kernels["odd"]?.bindings.first?.kind == "acceleration_structure")
    }
}
