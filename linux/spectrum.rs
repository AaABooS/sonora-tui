use std::f64::consts::TAU;

const N: usize = 2048;

// The caller supplies one complete interleaved stereo frame and 30 output doubles.
#[no_mangle]
pub unsafe extern "C" fn analyze(input: *const u8, output: *mut f64) {
    let bytes = std::slice::from_raw_parts(input, N * 8);
    let out = std::slice::from_raw_parts_mut(output, 30);
    let mut real = [0.0; N];
    let mut imag = [0.0; N];
    out.fill(0.0);
    for (i, pair) in bytes.chunks_exact(8).enumerate() {
        let l = f32::from_le_bytes(pair[..4].try_into().unwrap()) as f64;
        let r = f32::from_le_bytes(pair[4..].try_into().unwrap()) as f64;
        out[28] = out[28].max(l.abs());
        out[29] = out[29].max(r.abs());
        let index = i.reverse_bits() >> (usize::BITS - 11);
        real[index] = (l + r) * 0.25 * (1.0 - (TAU * i as f64 / (N-1) as f64).cos());
    }
    for stage in 1..=11 {
        let width = 1 << stage;
        let (sin, cos) = (-TAU / width as f64).sin_cos();
        let (mut x, mut y) = (1.0, 0.0);
        for offset in 0..width/2 {
            for a in (offset..N).step_by(width) {
                let b = a + width/2;
                let re = x * real[b] - y * imag[b];
                let im = y * real[b] + x * imag[b];
                real[b] = real[a] - re;
                imag[b] = imag[a] - im;
                real[a] += re;
                imag[a] += im;
            }
            (x,y) = (x*cos - y*sin, x*sin + y*cos);
        }
    }
    let bin = |i: usize| (40.0 * 400f64.powf(i as f64 / 28.0) * N as f64 / 32000.0).round() as usize;
    for band in 0..28 {
        let low = bin(band);
        let high = bin(band+1).max(low+1).min(N/2);
        let mut power = 0f64;
        for i in low..high {
            power = power.max(real[i]*real[i] + imag[i]*imag[i]);
        }
        let peak = power.sqrt() * 4.0 / N as f64;
        out[band] = ((20.0 * peak.max(1e-6).log10() + 68.0) / 62.0).clamp(0.0,1.0);
    }
}
