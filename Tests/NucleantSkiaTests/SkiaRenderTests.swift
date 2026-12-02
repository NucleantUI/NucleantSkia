//
//  SkiaRenderTests.swift
//  NucleantSkiaTests
//
//  Skia nodes through the device's render on macOS, with no window: each
//  node flushes its canvas in its update, and the context submits once for
//  all of them, between the last update and the device's own submission.
//  What each node's image holds afterwards is read back through Vulkan.
//
#if os(macOS)
import Testing
import CVulkan
import NucleantVulkan
@testable import NucleantSkia

/// On the main actor, as an app drives the device.
@MainActor
@Suite(.serialized)
struct SkiaRenderTests {

    /// A node of `width` × 8 cleared to `color`, in a slot.
    private func clearedNode(
        _ color: SIMD4<Float>, id: Int, width: Int = 16,
        context: SkiaVulkanContext, on device: VulkanRenderDevice<SkiaSlot>
    ) throws -> (node: SkiaShaderNode<SkiaSlot>, slot: SkiaSlot) {
        let node = try #require(device.makeSkiaWidgetNode(context: context, width: width, height: 8))
        try #require(node.canvas.surface?.canvas).clear(color)
        return (node, SkiaSlot(id: id, context: .skia(node)))
    }

    /// Three canvases drawn, one render: the context holds all three
    /// unsubmitted when the updates are done, has submitted them by the
    /// time the device submits, and each image holds what was drawn on it.
    @Test func oneRenderSubmitsEveryCanvasItDrewOnce() throws {
        let device = try VulkanRenderDevice<SkiaSlot>()
        final class Watch {
            weak var context: SkiaVulkanContext?
            var beforeItsSubmit: [Bool] = [], afterItsSubmit: [Bool] = []
        }
        let watch = Watch()
        // Added ahead of the context's own closure, and one after it.
        device.beforeSubmit.append { watch.beforeItsSubmit.append(watch.context?.hasUnsubmittedWork ?? false) }
        let context = try device.makeSkiaContext()
        watch.context = context
        device.beforeSubmit.append { watch.afterItsSubmit.append(watch.context?.hasUnsubmittedWork ?? true) }
        #expect(context.isSubmittedOncePerRender)

        let red = try clearedNode(SIMD4(1, 0, 0, 1), id: 1, context: context, on: device)
        let green = try clearedNode(SIMD4(0, 1, 0, 1), id: 2, context: context, on: device)
        let blue = try clearedNode(SIMD4(0, 0, 1, 1), id: 3, context: context, on: device)
        defer { for made in [red, green, blue] { made.node.destroyResources(device) } }

        #expect(!context.hasUnsubmittedWork)
        device.render([red.slot, green.slot, blue.slot])
        #expect(watch.beforeItsSubmit == [true])
        #expect(watch.afterItsSubmit == [false])

        expectPixel(try #require(device.readPixels(of: red.node, id: 1)), 16, 8, 4, [255, 0, 0, 255])
        expectPixel(try #require(device.readPixels(of: green.node, id: 2)), 16, 8, 4, [0, 255, 0, 255])
        expectPixel(try #require(device.readPixels(of: blue.node, id: 3)), 16, 8, 4, [0, 0, 255, 255])

        // Drawn on again and rendered again: the new drawing arrives.
        try #require(green.node.canvas.surface?.canvas).clear(SIMD4<Float>(1, 1, 0, 1))
        green.slot.needsRender = true
        red.slot.needsRender = false
        blue.slot.needsRender = false
        device.render([red.slot, green.slot, blue.slot])
        #expect(watch.beforeItsSubmit == [true, true])
        #expect(watch.afterItsSubmit == [false, false])
        expectPixel(try #require(device.readPixels(of: green.node, id: 2)), 16, 8, 4, [255, 255, 0, 255])
        expectPixel(try #require(device.readPixels(of: red.node, id: 1)), 16, 8, 4, [255, 0, 0, 255])
    }

    /// A context nothing submits for: its node submits its own drawing in
    /// its update, as every node did, and leaves nothing waiting.
    @Test func nodeOfAContextNothingSubmitsForSubmitsItself() throws {
        let device = try VulkanRenderDevice<SkiaSlot>()
        let context = try device.makeSkiaContext()
        context.isSubmittedOncePerRender = false
        let made = try clearedNode(SIMD4(0, 1, 1, 1), id: 1, context: context, on: device)
        defer { made.node.destroyResources(device) }

        final class Watch { var unsubmitted: [Bool] = [] }
        let watch = Watch()
        device.beforeSubmit.append { [weak context] in watch.unsubmitted.append(context?.hasUnsubmittedWork ?? true) }
        device.render([made.slot])
        #expect(watch.unsubmitted == [false])
        expectPixel(try #require(device.readPixels(of: made.node, id: 1)), 16, 8, 4, [0, 255, 255, 255])
    }

    /// A surface flushed without submitting waits with its context; a
    /// flush that submits takes it along.
    @Test func flushWithoutSubmittingWaitsForASubmit() throws {
        let device = try VulkanRenderDevice<SkiaSlot>()
        let context = try device.makeSkiaContext()
        let first = try clearedNode(SIMD4(1, 0, 0, 1), id: 1, context: context, on: device)
        let second = try clearedNode(SIMD4(0, 0, 1, 1), id: 2, context: context, on: device)
        defer { for made in [first, second] { made.node.destroyResources(device) } }
        let attachment = UInt32(VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL.rawValue)

        #expect(try #require(first.node.canvas.surface).flushWithoutSubmitting(finalLayout: attachment))
        #expect(context.hasUnsubmittedWork)
        #expect(context.submit())
        #expect(!context.hasUnsubmittedWork)

        #expect(try #require(first.node.canvas.surface).flushWithoutSubmitting(finalLayout: attachment))
        #expect(try #require(second.node.canvas.surface).flush(finalLayout: attachment, syncCpu: true))
        #expect(!context.hasUnsubmittedWork)
    }
}
#endif
