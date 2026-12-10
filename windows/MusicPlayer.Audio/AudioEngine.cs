using System;
using System.Threading;
using NAudio.Dsp;
using NAudio.Wave;

namespace TerminalMusic
{
    public sealed class AudioEngine : IDisposable
    {
        private MediaFoundationReader reader;
        private WaveOutEvent output;
        private AudioSignal signal;
        private double offset;
        private float gain = 0.65f;
        private float[] equalizer = new float[6];
        private Exception failure;

        public double Duration => reader == null ? 0 : reader.TotalTime.TotalSeconds;
        public double Position => output == null ? offset :
            Math.Min(Duration, offset + output.GetPosition() / (double)signal.WaveFormat.AverageBytesPerSecond);
        public string State => output == null ? "Stopped" : output.PlaybackState.ToString();
        public bool Ended => output != null && output.PlaybackState == PlaybackState.Stopped && signal.Ended;
        public string Error => Volatile.Read(ref failure)?.Message;
        public int SampleRate => signal?.WaveFormat.SampleRate ?? 0;
        public int Channels => signal?.WaveFormat.Channels ?? 0;

        public void Open(string path, double position)
        {
            Stop();
            Volatile.Write(ref failure, null);
            try
            {
                reader = new MediaFoundationReader(path);
                StartOutput(position);
            }
            catch
            {
                Stop();
                throw;
            }
        }

        public void Seek(double position)
        {
            if (reader == null || output == null) return;
            bool playing = output.PlaybackState == PlaybackState.Playing;
            DisposeOutput();
            StartOutput(position, playing);
        }

        private void StartOutput(double position, bool play = true)
        {
            offset = Math.Clamp(position, 0, Math.Max(0, Duration - 0.05));
            reader.CurrentTime = TimeSpan.FromSeconds(offset);
            signal = new AudioSignal(reader.ToSampleProvider());
            signal.SetEqualizer(equalizer);
            signal.Gain = gain;
            var device = new WaveOutEvent { DesiredLatency = 85, NumberOfBuffers = 3 };
            try
            {
                device.Init(signal.ToWaveProvider());
                device.PlaybackStopped += (_, args) =>
                {
                    if (args.Exception != null && ReferenceEquals(output, device))
                        Volatile.Write(ref failure, args.Exception);
                };
                output = device;
                if (play) device.Play();
                else { device.Play(); device.Pause(); }
            }
            catch
            {
                output = null;
                device.Dispose();
                throw;
            }
        }

        public void Pause() { output?.Pause(); }
        public void Play() { output?.Play(); }

        public void SetGain(int volume, bool muted)
        {
            gain = muted ? 0 : Math.Clamp(volume, 0, 100) / 100f;
            if (signal != null) signal.Gain = gain;
        }

        public void SetEqualizer(float[] values)
        {
            if (values.Length != 6) throw new ArgumentException("Expected six EQ bands.");
            equalizer = (float[])values.Clone();
            signal?.SetEqualizer(equalizer);
        }

        public float[] Spectrum() => signal?.Spectrum() ?? new float[28];
        public float[] Peaks() => signal?.Peaks() ?? new float[2];

        private void DisposeOutput()
        {
            var device = output;
            output = null;
            device?.Dispose();
            signal = null;
        }

        public void Stop()
        {
            DisposeOutput();
            reader?.Dispose();
            reader = null;
            offset = 0;
        }

        public void Dispose() => Stop();
    }

    internal sealed class AudioSignal : ISampleProvider
    {
        private const int Size = 2048;
        private const int AuditoryBands = 28;
        private static readonly float[] Centers = { 63, 180, 500, 1400, 4000, 10000 };
        private static readonly float[] Window = CreateWindow();
        private readonly ISampleProvider source;
        private readonly float[] ring = new float[Size];
        private readonly Complex[] fft = new Complex[Size];
        private readonly float[] peaks = new float[2];
        private readonly object gate = new object();
        private BiQuadFilter[,] filters;
        private int writeIndex;
        public volatile float Gain = 1;
        public volatile bool Ended;

        public WaveFormat WaveFormat => source.WaveFormat;
        public AudioSignal(ISampleProvider source) { this.source = source; }

        public void SetEqualizer(float[] gain)
        {
            var next = new BiQuadFilter[WaveFormat.Channels, Centers.Length];
            for (int channel = 0; channel < WaveFormat.Channels; channel++)
                for (int band = 0; band < Centers.Length; band++)
                    if (Math.Abs(gain[band]) > 0.001 && Centers[band] < WaveFormat.SampleRate * 0.45f)
                        next[channel, band] = BiQuadFilter.PeakingEQ(WaveFormat.SampleRate, Centers[band], 0.95f, gain[band]);
            Volatile.Write(ref filters, next);
        }

        public int Read(float[] buffer, int offset, int count)
        {
            int read = source.Read(buffer, offset, count);
            if (read == 0) { Ended = true; return 0; }
            int channels = WaveFormat.Channels;
            var current = Volatile.Read(ref filters);
            float volume = Gain;
            float left = 0, right = 0;
            lock (gate)
            {
                for (int i = 0; i + channels <= read; i += channels)
                {
                    float mono = 0;
                    for (int channel = 0; channel < channels; channel++)
                    {
                        int slot = offset + i + channel;
                        float sample = buffer[slot];
                        if (current != null)
                            for (int band = 0; band < Centers.Length; band++)
                                if (current[channel, band] != null) sample = current[channel, band].Transform(sample);
                        sample = Math.Clamp(sample, -1, 1);
                        if (channel == 0) left = Math.Max(left, Math.Abs(sample));
                        if (channel == 1) right = Math.Max(right, Math.Abs(sample));
                        mono += sample;
                        buffer[slot] = sample * volume;
                    }
                    ring[writeIndex] = mono / channels;
                    writeIndex = (writeIndex + 1) % Size;
                }
                peaks[0] = left;
                peaks[1] = channels == 1 ? left : right;
            }
            return read;
        }

        public float[] Peaks()
        {
            lock (gate) return (float[])peaks.Clone();
        }

        public float[] Spectrum()
        {
            lock (gate)
                for (int i = 0; i < Size; i++)
                {
                    fft[i].X = ring[(writeIndex + i) % Size] * Window[i];
                    fft[i].Y = 0;
                }
            FastFourierTransform.FFT(true, 11, fft);
            var levels = new float[AuditoryBands];
            double hzPerBin = WaveFormat.SampleRate / (double)Size;
            double low = Math.Max(40, hzPerBin);
            double high = Math.Min(16000, WaveFormat.SampleRate * 0.48);
            for (int band = 0; band < levels.Length; band++)
            {
                double from = low * Math.Pow(high / low, band / (double)levels.Length);
                double to = low * Math.Pow(high / low, (band + 1) / (double)levels.Length);
                int start = Math.Max(1, (int)Math.Round(from / hzPerBin));
                int end = Math.Min(Size / 2, Math.Max(start + 1, (int)Math.Round(to / hzPerBin)));
                double energy = 0;
                for (int bin = start; bin < end; bin++)
                    energy = Math.Max(energy, fft[bin].X * fft[bin].X + fft[bin].Y * fft[bin].Y);
                double db = 10 * Math.Log10(Math.Max(energy * 16, 1e-12));
                levels[band] = (float)Math.Clamp((db + 68) / 62, 0, 1);
            }
            return levels;
        }

        private static float[] CreateWindow()
        {
            var result = new float[Size];
            for (int i = 0; i < Size; i++)
                result[i] = (float)(0.5 - 0.5 * Math.Cos(2 * Math.PI * i / (Size - 1)));
            return result;
        }
    }
}
