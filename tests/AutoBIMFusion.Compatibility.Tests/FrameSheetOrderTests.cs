using AutoBIMFusion.QuickPdf.Frames;

internal static class FrameSheetOrderTests
{
    internal static void Run()
    {
        AssertOrder("empty list stays empty", []);
        AssertOrder("single frame unchanged", [(10, 20)], Sheet(10, 20));

        AssertOrder(
            "2x2 grid is left-to-right then top-to-bottom",
            [(0, 100), (100, 100), (0, 0), (100, 0)],
            Sheet(0, 0), Sheet(100, 0), Sheet(0, 100), Sheet(100, 100));

        AssertOrder(
            "shuffled row prints left-to-right",
            [(0, 0), (100, 0), (200, 0)],
            Sheet(100, 0), Sheet(0, 0), Sheet(200, 0));

        AssertOrder(
            "column prints top then bottom",
            [(0, 100), (0, 0)],
            Sheet(0, 0), Sheet(0, 100));

        AssertOrder(
            "same center Y forms a row despite different top edges",
            [(0, 100), (100, 100)],
            Sheet(100, 100, height: 200), Sheet(0, 100, height: 20));

        DetectedFrame horA = new(0, 0, 400, 100, [1]);
        DetectedFrame horB = new(120, 0, 220, 100, [2]);
        DetectedFrame horC = new(40, 0, 120, 100, [3]);
        AssertReferenceOrder(
            "midpoint anchor X takes precedence over left edge and center X",
            [horA, horB, horC],
            [horC, horA, horB]);

        DetectedFrame verA = new(-25, 0, 75, 400, [1]);
        DetectedFrame verB = new(-25, 120, 75, 220, [2]);
        DetectedFrame verC = new(-25, 40, 75, 120, [3]);
        AssertReferenceOrder(
            "midpoint anchor Y takes precedence over bottom edge and center Y",
            [verA, verB, verC],
            [verB, verA, verC]);

        DetectedFrame top = new(0, 300, 100, 500, [1]);
        DetectedFrame bottom = new(0, 100, 100, 250, [2]);
        DetectedFrame tall = new(200, 0, 300, 420, [3]);
        AssertReferenceOrder(
            "tall frame overlapping two rows joins row with closer anchor Y",
            [tall, bottom, top],
            [top, bottom, tall]);

        AssertOrder(
            "small frame inside tall frame band joins its row",
            [(0, 0), (100, 100)],
            Sheet(0, 0, height: 400), Sheet(100, 100, height: 20));

        AssertOrder(
            "near centers with tall frames form one row",
            [(0, 100), (100, 101)],
            Sheet(0, 100, height: 1000), Sheet(100, 101, height: 1000));

        AssertOrder(
            "bottom-aligned frames of different heights form one row",
            [(0, 100), (100, 10)],
            Sheet(0, 100, height: 200), Sheet(100, 10, height: 20));

        AssertOrder(
            "top-aligned frames of different heights form one row",
            [(0, 100), (100, 190)],
            Sheet(0, 100, height: 200), Sheet(100, 190, height: 20));

        AssertOrder(
            "vertical jitter within half height keeps one row",
            [(0, 0), (100, 10)],
            Sheet(0, 0), Sheet(100, 10));

        AssertOrder(
            "stacked wide sheets with a gap stay separate rows",
            [(0, 200), (0, 0)],
            Sheet(0, 0, width: 1000, height: 100), Sheet(0, 200, width: 1000, height: 100));

        AssertOrder(
            "negative coordinates use the same directions",
            [(-200, -50), (-100, -50), (-200, -150), (-100, -150)],
            Sheet(-200, -150), Sheet(-100, -50), Sheet(-100, -150), Sheet(-200, -50));

        DetectedFrame[] grid3x2 =
        [
            Sheet(200, 0), Sheet(0, 50), Sheet(100, 0),
            Sheet(200, 50), Sheet(0, 0), Sheet(100, 50)
        ];
        (double X, double Y)[] grid3x2Order =
        [
            (0, 50), (100, 50), (200, 50),
            (0, 0), (100, 0), (200, 0)
        ];
        AssertOrder("3x2 shuffled grid", grid3x2Order, grid3x2);
        AssertOrder("reversed input keeps the same print order", grid3x2Order, [.. grid3x2.AsEnumerable().Reverse()]);

        DetectedFrame first = new(-25, -25, 75, 75, [42]);
        DetectedFrame second = new(-50, -100, 150, 300, [7]);
        AssertReferenceOrder(
            "equal anchors preserve detected frames and input order",
            [first, second],
            [first, second]);

        DetectedFrame narrow = new(-25, -25, 25, 25, [1]);
        DetectedFrame wide = new(-100, -50, 100, 50, [2]);
        AssertReferenceOrder(
            "same center orders wider frame first by midpoint anchor",
            [narrow, wide],
            [wide, narrow]);
    }

    private static void AssertReferenceOrder(string name, DetectedFrame[] input, DetectedFrame[] expected)
    {
        if (!FrameSheetOrder.Sort(input).SequenceEqual(expected))
        {
            throw new InvalidOperationException(name);
        }
    }

    private static DetectedFrame Sheet(double centerX, double centerY, double width = 50, double height = 50)
    {
        return new DetectedFrame(
            centerX - width / 2, centerY - height / 2,
            centerX + width / 2, centerY + height / 2, []);
    }

    private static void AssertOrder(string name, (double X, double Y)[] expected, params DetectedFrame[] frames)
    {
        (double X, double Y)[] actual =
        [
            .. FrameSheetOrder.Sort(frames).Select(frame => ((frame.MinX + frame.MaxX) / 2, (frame.MinY + frame.MaxY) / 2))
        ];
        if (!actual.SequenceEqual(expected))
        {
            throw new InvalidOperationException(
                name + ": expected " + string.Join(", ", expected) + "; actual " + string.Join(", ", actual));
        }
    }
}
