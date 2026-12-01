//! Isolated worker process that loads and renders After Effects plugins (.plugin / .aex) via aexlo.
use aexlo::{Depth32, Depth8, Host, Layer, ParamKind, ParamValue, Pixel, PixelDepthKind, Time};
use std::fs::File;
use std::io::{self, BufReader, BufWriter, Read, Write};
use std::path::PathBuf;

// Duplicate stdout to a private FD and point stdout to stderr so plugin printf() calls cannot corrupt IPC.
#[cfg(unix)]
fn detach_protocol_stdout() -> io::Result<File> {
    use std::os::unix::io::FromRawFd;
    unsafe {
        let proto_fd = libc::fcntl(1, libc::F_DUPFD_CLOEXEC, 3);
        if proto_fd < 0 {
            return Err(io::Error::last_os_error());
        }
        if libc::dup2(2, 1) < 0 {
            let err = io::Error::last_os_error();
            libc::close(proto_fd);
            return Err(err);
        }
        Ok(File::from_raw_fd(proto_fd))
    }
}

#[cfg(windows)]
fn detach_protocol_stdout() -> io::Result<File> {
    use std::os::windows::io::{FromRawHandle, RawHandle};
    unsafe extern "system" {
        fn GetCurrentProcess() -> RawHandle;
        fn GetStdHandle(n: u32) -> RawHandle;
        fn SetStdHandle(n: u32, h: RawHandle) -> i32;
        fn DuplicateHandle(
            src_proc: RawHandle,
            src: RawHandle,
            dst_proc: RawHandle,
            dst: *mut RawHandle,
            access: u32,
            inherit: i32,
            options: u32,
        ) -> i32;
    }
    unsafe extern "C" {
        fn _dup2(fd1: i32, fd2: i32) -> i32;
    }
    const STD_OUTPUT_HANDLE: u32 = (-11i32) as u32;
    const STD_ERROR_HANDLE: u32 = (-12i32) as u32;
    const DUPLICATE_SAME_ACCESS: u32 = 2;
    const INVALID_HANDLE: RawHandle = (-1isize) as RawHandle;
    unsafe {
        let cur = GetCurrentProcess();
        let orig_out = GetStdHandle(STD_OUTPUT_HANDLE);
        if orig_out.is_null() || orig_out == INVALID_HANDLE {
            return Err(io::Error::last_os_error());
        }
        let mut proto: RawHandle = std::ptr::null_mut();
        if DuplicateHandle(cur, orig_out, cur, &mut proto, 0, 0, DUPLICATE_SAME_ACCESS) == 0
            || proto.is_null()
            || proto == INVALID_HANDLE
        {
            return Err(io::Error::last_os_error());
        }
        let err = GetStdHandle(STD_ERROR_HANDLE);
        if !err.is_null() && err != INVALID_HANDLE {
            SetStdHandle(STD_OUTPUT_HANDLE, err);
        }
        // Also redirect CRT fd 1 so C/C++ plugin printf() cannot corrupt IPC.
        let _ = _dup2(2, 1);
        Ok(File::from_raw_handle(proto))
    }
}

fn clean_field(s: &str) -> String {
    s.chars()
        .map(|c| match c {
            '\t' | '\r' | '\n' => ' ',
            _ => c,
        })
        .collect::<String>()
        .trim()
        .to_string()
}

fn run_probe(path: &PathBuf, out: &mut dyn Write) -> Result<(), Box<dyn std::error::Error>> {
    let mut fx = Host::get().load(path)?;
    let about = fx.about().unwrap_or_default();
    writeln!(out, "ABOUT\t{}", clean_field(&about))?;
    writeln!(
        out,
        "CAPS\t{}\t{}\t{}\t{}\t{}",
        u8::from(fx.supports_gpu()),
        u8::from(fx.supports_smart_render()),
        u8::from(fx.supports_depth(PixelDepthKind::U8)),
        u8::from(fx.supports_depth(PixelDepthKind::U16)),
        u8::from(fx.supports_depth(PixelDepthKind::F32)),
    )?;

    let count = fx.param_count();
    for i in 1..count {
        let Some(kind) = fx.param_kind(i) else {
            continue;
        };
        let label = clean_field(&fx.param_name(i).unwrap_or_default());
        match kind {
            ParamKind::GroupStart => {
                writeln!(out, "GROUP_START\t{i}\t{label}")?;
                continue;
            }
            ParamKind::GroupEnd => {
                writeln!(out, "GROUP_END\t{i}")?;
                continue;
            }
            _ => {}
        }
        if fx.param_hidden(i) {
            continue;
        }
        let val = fx.get_param(i);
        match kind {
            ParamKind::FloatSlider => {
                let (lo, hi) = fx.param_slider_range(i).unwrap_or((0.0, 100.0));
                let usual = match val {
                    Some(ParamValue::Float(v)) => v,
                    _ => lo,
                };
                writeln!(out, "PARAM\t{i}\tfloat\t{label}\t{lo}\t{hi}\t{usual}")?;
            }
            ParamKind::FixedSlider => {
                let (lo, hi) = fx.param_slider_range(i).unwrap_or((0.0, 100.0));
                let usual = match val {
                    Some(ParamValue::Fixed(v)) => v as f64,
                    _ => lo,
                };
                writeln!(out, "PARAM\t{i}\tfixed\t{label}\t{lo}\t{hi}\t{usual}")?;
            }
            ParamKind::Slider => {
                let (lo, hi) = fx.param_slider_range(i).unwrap_or((0.0, 100.0));
                let usual = match val {
                    Some(ParamValue::Slider(v)) => v as f64,
                    _ => lo,
                };
                writeln!(out, "PARAM\t{i}\tslider\t{label}\t{lo}\t{hi}\t{usual}")?;
            }
            ParamKind::Angle => {
                let usual = match val {
                    Some(ParamValue::Angle(v)) => v as f64,
                    _ => 0.0,
                };
                writeln!(out, "PARAM\t{i}\tangle\t{label}\t-360\t360\t{usual}")?;
            }
            ParamKind::Checkbox => {
                let usual = match val {
                    Some(ParamValue::Checkbox(b)) => u8::from(b),
                    _ => 0,
                };
                writeln!(out, "PARAM\t{i}\tcheck\t{label}\t0\t1\t{usual}")?;
            }
            ParamKind::Popup => {
                let choices: Vec<String> = fx
                    .param_choices(i)
                    .unwrap_or_default()
                    .into_iter()
                    .map(|c| clean_field(&c).replace('|', "/"))
                    .collect();
                let n = choices.len().max(1);
                let usual = match val {
                    Some(ParamValue::Popup(v)) => v.clamp(1, n as i32),
                    _ => 1,
                };
                writeln!(
                    out,
                    "PARAM\t{i}\tpopup\t{label}\t1\t{n}\t{usual}\t{}",
                    choices.join("|")
                )?;
            }
            ParamKind::Point => {
                let (iw, ih) = fx.input_size();
                let (w, h) = (iw.max(1) as f64, ih.max(1) as f64);
                let (x, y) = match val {
                    Some(ParamValue::Point { x, y }) => (x as f64 / w, y as f64 / h),
                    _ => (0.5, 0.5),
                };
                writeln!(out, "PARAM\t{i}\tpoint\t{label}\t{x}\t{y}")?;
            }
            ParamKind::Point3D => {
                let (iw, ih) = fx.input_size();
                let (w, h) = (iw.max(1) as f64, ih.max(1) as f64);
                let (x, y, z) = match val {
                    Some(ParamValue::Point3D { x, y, z }) => (x / w, y / h, z),
                    _ => (0.5, 0.5, 0.0),
                };
                writeln!(out, "PARAM\t{i}\tpoint3d\t{label}\t{x}\t{y}\t{z}")?;
            }
            ParamKind::Color => {
                let (r, g, b, a) = match val {
                    Some(ParamValue::Color {
                        red,
                        green,
                        blue,
                        alpha,
                    }) => (red, green, blue, alpha),
                    _ => (255, 255, 255, 255),
                };
                writeln!(out, "PARAM\t{i}\tcolor\t{label}\t{r}\t{g}\t{b}\t{a}")?;
            }
            ParamKind::Layer => {
                writeln!(out, "PARAM\t{i}\tlayer\t{label}")?;
            }
            _ => {}
        }
    }
    out.flush()?;
    Ok(())
}

fn read_u8(r: &mut impl Read) -> io::Result<u8> {
    let mut b = [0u8; 1];
    r.read_exact(&mut b)?;
    Ok(b[0])
}
fn read_u32(r: &mut impl Read) -> io::Result<u32> {
    let mut b = [0u8; 4];
    r.read_exact(&mut b)?;
    Ok(u32::from_le_bytes(b))
}
fn read_i32(r: &mut impl Read) -> io::Result<i32> {
    let mut b = [0u8; 4];
    r.read_exact(&mut b)?;
    Ok(i32::from_le_bytes(b))
}
fn read_f64(r: &mut impl Read) -> io::Result<f64> {
    let mut b = [0u8; 8];
    r.read_exact(&mut b)?;
    Ok(f64::from_le_bytes(b))
}

// Must match ParamTag in engine/community/after_effects_plugin/ae_plugin_fx.cpp.
const TAG_FLOAT: u8 = 0;
const TAG_FIXED: u8 = 1;
const TAG_SLIDER: u8 = 2;
const TAG_ANGLE: u8 = 3;
const TAG_CHECK: u8 = 4;
const TAG_POPUP: u8 = 5;
const TAG_POINT: u8 = 6;
const TAG_POINT3D: u8 = 7;
const TAG_COLOR: u8 = 8;
const TAG_LAYER: u8 = 9;

fn layer_f32_from_rgba_bytes(bytes: &[u8], w: u32, h: u32) -> Result<Layer<Depth32>, String> {
    let count = (w as usize)
        .checked_mul(h as usize)
        .ok_or_else(|| "f32 layer pixel count overflow".to_string())?;
    if bytes.len() != count * 16 {
        return Err(format!("f32 layer byte mismatch: got {}, expected {}", bytes.len(), count * 16));
    }
    let mut pixels = Vec::with_capacity(count);
    for chunk in bytes.chunks_exact(16) {
        let r = f32::from_le_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]);
        let g = f32::from_le_bytes([chunk[4], chunk[5], chunk[6], chunk[7]]);
        let b = f32::from_le_bytes([chunk[8], chunk[9], chunk[10], chunk[11]]);
        let a = f32::from_le_bytes([chunk[12], chunk[13], chunk[14], chunk[15]]);
        pixels.push(Pixel::<Depth32>::from_rgba([r, g, b, a]));
    }
    Layer::<Depth32>::new(w, h, pixels).map_err(|e| e.to_string())
}

fn write_layer_f32_rgba_bytes(layer: &Layer<Depth32>, out: &mut Vec<u8>) {
    out.clear();
    out.reserve(layer.len() * 16);
    for px in layer.pixels() {
        let [r, g, b, a] = px.to_rgba();
        out.extend_from_slice(&r.to_le_bytes());
        out.extend_from_slice(&g.to_le_bytes());
        out.extend_from_slice(&b.to_le_bytes());
        out.extend_from_slice(&a.to_le_bytes());
    }
}

fn run_serve(path: &PathBuf, out_file: File) -> Result<(), Box<dyn std::error::Error>> {
    let mut fx = Host::get().load(path)?;
    let mut out = BufWriter::new(out_file);
    let mut inp = BufReader::new(io::stdin());
    out.write_all(b"AEW3")?;
    out.flush()?;

    let mut out_buf: Vec<u8> = Vec::new();

    loop {
        let mut head = [0u8; 4];
        match inp.read_exact(&mut head) {
            Ok(()) => {}
            Err(e) if e.kind() == io::ErrorKind::UnexpectedEof => break,
            Err(e) => return Err(e.into()),
        }
        let w = u32::from_le_bytes(head);
        let h = read_u32(&mut inp)?;
        let ds_den = read_u32(&mut inp)?.clamp(1, 8) as u16;
        let pixel_fmt = read_u8(&mut inp)?;
        if pixel_fmt > 1 {
            return Err(format!("unknown pixel format {pixel_fmt}").into());
        }
        let use_f32 = pixel_fmt == 1;
        let bpp: usize = if use_f32 { 16 } else { 4 };
        let time_sec = read_f64(&mut inp)?;
        let fps = read_f64(&mut inp)?;
        let param_count = read_u32(&mut inp)?;

        const MAX_DIM: u32 = 16384;
        if w == 0 || h == 0 || w > MAX_DIM || h > MAX_DIM {
            return Err(format!("invalid frame dimensions {w}x{h}").into());
        }
        let in_bytes = (w as usize)
            .checked_mul(h as usize)
            .and_then(|p| p.checked_mul(bpp))
            .ok_or("frame byte size overflow")?;

        enum PendingParam {
            Val(ParamValue),
            ClearLayer,
            Layer(Vec<u8>, u32, u32),
        }
        let mut pending: Vec<(usize, PendingParam)> = Vec::with_capacity(param_count.min(4096) as usize);

        for _ in 0..param_count {
            let idx = read_u32(&mut inp)? as usize;
            let tag = read_u8(&mut inp)?;
            match tag {
                TAG_FLOAT => {
                    let v = read_f64(&mut inp)?;
                    pending.push((idx, PendingParam::Val(ParamValue::Float(v))));
                }
                TAG_FIXED => {
                    let v = read_f64(&mut inp)?;
                    pending.push((idx, PendingParam::Val(ParamValue::Fixed(v as f32))));
                }
                TAG_SLIDER => {
                    let v = read_i32(&mut inp)?;
                    pending.push((idx, PendingParam::Val(ParamValue::Slider(v))));
                }
                TAG_ANGLE => {
                    let v = read_f64(&mut inp)?;
                    pending.push((idx, PendingParam::Val(ParamValue::Angle(v as f32))));
                }
                TAG_CHECK => {
                    let v = read_u8(&mut inp)?;
                    pending.push((idx, PendingParam::Val(ParamValue::Checkbox(v != 0))));
                }
                TAG_POPUP => {
                    let v = read_i32(&mut inp)?;
                    pending.push((idx, PendingParam::Val(ParamValue::Popup(v))));
                }
                TAG_POINT => {
                    let x = read_f64(&mut inp)?;
                    let y = read_f64(&mut inp)?;
                    pending.push((idx, PendingParam::Val(ParamValue::Point { x: x as f32, y: y as f32 })));
                }
                TAG_POINT3D => {
                    let x = read_f64(&mut inp)?;
                    let y = read_f64(&mut inp)?;
                    let z = read_f64(&mut inp)?;
                    pending.push((idx, PendingParam::Val(ParamValue::Point3D { x, y, z })));
                }
                TAG_COLOR => {
                    let r = read_u8(&mut inp)?;
                    let g = read_u8(&mut inp)?;
                    let b = read_u8(&mut inp)?;
                    let a = read_u8(&mut inp)?;
                    pending.push((
                        idx,
                        PendingParam::Val(ParamValue::Color {
                            red: r,
                            green: g,
                            blue: b,
                            alpha: a,
                        }),
                    ));
                }
                TAG_LAYER => {
                    let lw = read_u32(&mut inp)?;
                    let lh = read_u32(&mut inp)?;
                    if lw == 0 || lh == 0 {
                        pending.push((idx, PendingParam::ClearLayer));
                    } else {
                        if lw > MAX_DIM || lh > MAX_DIM {
                            return Err(format!("invalid layer param dimensions {lw}x{lh}").into());
                        }
                        let n = (lw as usize)
                            .checked_mul(lh as usize)
                            .and_then(|p| p.checked_mul(bpp))
                            .ok_or("layer param byte size overflow")?;
                        let mut layer_buf = vec![0u8; n];
                        inp.read_exact(&mut layer_buf)?;
                        pending.push((idx, PendingParam::Layer(layer_buf, lw, lh)));
                    }
                }
                _ => {
                    return Err(format!("unknown param tag {tag}").into());
                }
            }
        }

        let mut in_buf = vec![0u8; in_bytes];
        inp.read_exact(&mut in_buf)?;

        let eff_fps = if fps.is_finite() && fps > 0.0 { fps } else { 60.0 };
        let ae_time = if (eff_fps - 23.976).abs() < 0.01 {
            let step: i32 = 1001;
            let scale: u32 = 24000;
            let frame = (time_sec * 24000.0 / 1001.0).round().clamp(i32::MIN as f64 / 2000.0, i32::MAX as f64 / 2000.0) as i32;
            Time::new(frame * step, step, scale).unwrap_or_else(|| Time::frame(frame, 24))
        } else if (eff_fps - 29.97).abs() < 0.01 {
            let step: i32 = 1001;
            let scale: u32 = 30000;
            let frame = (time_sec * 30000.0 / 1001.0).round().clamp(i32::MIN as f64 / 2000.0, i32::MAX as f64 / 2000.0) as i32;
            Time::new(frame * step, step, scale).unwrap_or_else(|| Time::frame(frame, 30))
        } else if (eff_fps - 59.94).abs() < 0.02 {
            let step: i32 = 1001;
            let scale: u32 = 60000;
            let frame = (time_sec * 60000.0 / 1001.0).round().clamp(i32::MIN as f64 / 2000.0, i32::MAX as f64 / 2000.0) as i32;
            Time::new(frame * step, step, scale).unwrap_or_else(|| Time::frame(frame, 60))
        } else {
            let rate = eff_fps.round().clamp(1.0, 10000.0) as u32;
            let frame = (time_sec * rate as f64).round().clamp(i32::MIN as f64, i32::MAX as f64) as i32;
            Time::frame(frame, rate)
        };
        fx.set_downsample(1, ds_den);
        fx.set_render_size(w, h);
        fx.set_time(ae_time);

        let render_res: Result<(), String> = (|| {
            // Apply input layer BEFORE set_param so resolution changes do not reset Point params.
            if use_f32 {
                let layer = layer_f32_from_rgba_bytes(&in_buf, w, h)?;
                fx.set_input_layer(layer);
            } else {
                let layer = Layer::<Depth8>::from_rgba8(in_buf, w, h).map_err(|e| e.to_string())?;
                fx.set_input_layer(layer);
            }
            for (idx, p) in pending {
                match p {
                    PendingParam::Val(v) => {
                        let _ = fx.set_param(idx, v);
                    }
                    PendingParam::ClearLayer => {
                        let _ = fx.clear_layer_param(idx);
                    }
                    PendingParam::Layer(buf, lw, lh) => {
                        if use_f32 {
                            if let Ok(l) = layer_f32_from_rgba_bytes(&buf, lw, lh) {
                                let _ = fx.set_layer_param(idx, Some(l));
                            }
                        } else if let Ok(l) = Layer::<Depth8>::from_rgba8(buf, lw, lh) {
                            let _ = fx.set_layer_param(idx, Some(l));
                        }
                    }
                }
            }
            fx.render_frame().map_err(|e| e.to_string())
        })();

        match render_res {
            Ok(()) => {
                let (ow, oh) = fx.output_size();
                let write_res: Result<(), String> = if use_f32 {
                    fx.read_output::<Depth32>()
                        .map(|layer| write_layer_f32_rgba_bytes(&layer, &mut out_buf))
                        .map_err(|e| e.to_string())
                } else {
                    let out_bytes = (ow as usize) * (oh as usize) * 4;
                    out_buf.resize(out_bytes, 0);
                    fx.write_output_rgba8(&mut out_buf).map_err(|e| e.to_string())
                };
                if let Err(msg) = write_res {
                    out.write_all(&1u32.to_le_bytes())?;
                    out.write_all(&(msg.len() as u32).to_le_bytes())?;
                    out.write_all(msg.as_bytes())?;
                } else {
                    out.write_all(&0u32.to_le_bytes())?;
                    out.write_all(&ow.to_le_bytes())?;
                    out.write_all(&oh.to_le_bytes())?;
                    out.write_all(&out_buf)?;
                }
            }
            Err(msg) => {
                out.write_all(&1u32.to_le_bytes())?;
                out.write_all(&(msg.len() as u32).to_le_bytes())?;
                out.write_all(msg.as_bytes())?;
            }
        }
        out.flush()?;
    }
    Ok(())
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.len() != 2 {
        eprintln!("Usage: motolii_ae_worker (--probe|--serve) <plugin>");
        std::process::exit(2);
    }
    let proto_out = match detach_protocol_stdout() {
        Ok(f) => f,
        Err(e) => {
            eprintln!("motolii_ae_worker failed to detach protocol stdout: {e}");
            std::process::exit(1);
        }
    };
    let path = PathBuf::from(&args[1]);
    let res = match args[0].as_str() {
        "--probe" => {
            let mut out = BufWriter::new(proto_out);
            run_probe(&path, &mut out)
        }
        "--serve" => run_serve(&path, proto_out),
        _ => {
            eprintln!("Unknown mode: {}", args[0]);
            std::process::exit(2);
        }
    };
    if let Err(e) = res {
        eprintln!("motolii_ae_worker error: {e}");
        std::process::exit(1);
    }
}
