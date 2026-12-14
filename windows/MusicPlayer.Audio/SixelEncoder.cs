using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;

namespace TerminalMusic
{
    // Encode an opaque 24-bit BGR bitmap using up to 256 image-specific colors.
    public static class SixelEncoder
    {
        private sealed class Sample
        {
            public int Key, Count, R, G, B;
            public int Channel(int axis) => axis == 0 ? R / Count : axis == 1 ? G / Count : B / Count;
        }

        private sealed class Box
        {
            public List<Sample> Samples;
            public int Count, Axis, Range;

            public Box(List<Sample> samples)
            {
                Samples = samples;
                Count = samples.Sum(s => s.Count);
                for (int axis = 0; axis < 3; axis++)
                {
                    int range = samples.Max(s => s.Channel(axis)) - samples.Min(s => s.Channel(axis));
                    if (range > Range) { Axis = axis; Range = range; }
                }
            }

            public Box Split()
            {
                Samples.Sort((a, b) => a.Channel(Axis).CompareTo(b.Channel(Axis)));
                int index = 0, count = 0;
                do { count += Samples[index++].Count; }
                while (index < Samples.Count - 1 && count < Count / 2);
                return new Box(Samples.GetRange(index, Samples.Count - index));
            }
        }

        private static int ColorKey(int r, int g, int b) => ((r >> 2) << 12) | ((g >> 2) << 6) | (b >> 2);
        private static int Percent(int sum, int count) => (int)Math.Round(sum / (count * 2.55));

        public static string Encode(byte[] bgr, int width, int height, int stride)
        {
            var histogram = new Dictionary<int, Sample>();
            var keys = new int[width * height];
            for (int y = 0; y < height; y++)
            {
                for (int x = 0; x < width; x++)
                {
                    int offset = y * stride + 3 * x;
                    int b = bgr[offset], g = bgr[offset + 1], r = bgr[offset + 2];
                    int key = ColorKey(r, g, b);
                    keys[y * width + x] = key;
                    if (!histogram.TryGetValue(key, out var sample))
                        histogram[key] = sample = new Sample { Key = key };
                    sample.Count++; sample.R += r; sample.G += g; sample.B += b;
                }
            }

            var boxes = new List<Box> { new Box(histogram.Values.ToList()) };
            while (boxes.Count < 256)
            {
                int best = -1;
                long weight = 0;
                for (int i = 0; i < boxes.Count; i++)
                {
                    var box = boxes[i];
                    long score = (long)box.Count * box.Range;
                    if (box.Samples.Count > 1 && score > weight) { best = i; weight = score; }
                }
                if (best < 0) break;
                var left = boxes[best];
                var right = left.Split();
                var remaining = left.Samples.GetRange(0, left.Samples.Count - right.Samples.Count);
                boxes[best] = new Box(remaining);
                boxes.Add(right);
            }

            var indices = new byte[1 << 18];
            var output = new StringBuilder();
            output.Append("\u001bP0;1;0q\"1;1;").Append(width).Append(';').Append(height);
            for (int i = 0; i < boxes.Count; i++)
            {
                var box = boxes[i];
                foreach (var sample in box.Samples) indices[sample.Key] = (byte)i;
                output.Append('#').Append(i).Append(";2;")
                      .Append(Percent(box.Samples.Sum(s => s.R), box.Count)).Append(';')
                      .Append(Percent(box.Samples.Sum(s => s.G), box.Count)).Append(';')
                      .Append(Percent(box.Samples.Sum(s => s.B), box.Count));
            }

            var bands = new byte[boxes.Count * width];
            var rightEdge = new int[boxes.Count];
            for (int y = 0; y < height; y += 6)
            {
                if (y != 0) output.Append('-');
                Array.Clear(bands);
                Array.Fill(rightEdge, -1);
                for (int dy = 0; dy < 6 && y + dy < height; dy++)
                {
                    for (int x = 0; x < width; x++)
                    {
                        int color = indices[keys[(y + dy) * width + x]];
                        bands[color * width + x] |= (byte)(1 << dy);
                        if (rightEdge[color] < x) rightEdge[color] = x;
                    }
                }
                bool previous = false;
                for (int color = 0; color < boxes.Count; color++)
                {
                    if (rightEdge[color] < 0) continue;
                    if (previous) output.Append('$');
                    previous = true;
                    output.Append('#').Append(color);
                    int start = color * width;
                    for (int x = 0; x <= rightEdge[color];)
                    {
                        byte mask = bands[start + x];
                        int run = 1;
                        while (x + run <= rightEdge[color] && bands[start + x + run] == mask) run++;
                        char value = (char)(63 + mask);
                        if (run >= 4) output.Append('!').Append(run).Append(value);
                        else output.Append(value, run);
                        x += run;
                    }
                }
            }
            return output.Append("\u001b\\").ToString();
        }
    }
}
