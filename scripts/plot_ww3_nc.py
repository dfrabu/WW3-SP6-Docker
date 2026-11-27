#!/usr/bin/env python3
"""Gera figuras e GIFs animados (colormap jet) para variáveis de um NetCDF WW3.

Cria:
  figs/<variavel>/<variavel>_tNNN_YYYYMMDDTHHMMSSZ.png
  figs/<variavel>/<variavel>.gif

Também gera produtos derivados:
  figs/hsdir/  - altura significativa (hs) + contornos + vetores de direção média das ondas
  figs/vento/  - magnitude do vento + vetores de direção do vento

Uso:
  python3 scripts/plot_ww3_nc.py --nc work/atlantic/ww3.202611.nc --outdir work/atlantic/figs --step-hours 3 --threads 8
"""
from __future__ import annotations

import argparse
import os
from concurrent.futures import ProcessPoolExecutor, as_completed
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
import numpy as np  # noqa: E402
import xarray as xr  # noqa: E402
from PIL import Image  # noqa: E402

# Variáveis ignoradas na geração de figuras/GIFs
SKIP_VARS = {"MAPSTA"}

# Traduções PT-BR
VAR_PT = {
    "dpt": "Profundidade",
    "uwnd": "Componente zonal do vento (u10)",
    "vwnd": "Componente meridional do vento (v10)",
    "hs": "Altura significativa de ondas",
    "t02": "Período médio de onda (T02)",
    "t01": "Período médio de onda (T01)",
    "fp": "Frequência de pico",
    "dir": "Direção média das ondas",
    "spr": "Espalhamento direcional",
    "dp": "Direção de pico das ondas",
}

UNIT_PT = {
    "m": "m",
    "s": "s",
    "degree": "graus",
    "degrees": "graus",
    "deg": "graus",
    "radian": "rad",
    "radians": "rad",
    "1": "1",
}


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser()
    p.add_argument("--nc", required=True, help="Arquivo NetCDF WW3 de saída")
    p.add_argument("--outdir", required=True, help="Diretório base de saída (ex.: work/atlantic/figs)")
    p.add_argument("--step-hours", type=float, default=3.0, help="Intervalo entre tempos plotados (horas)")
    p.add_argument("--cmap", default="jet", help="Colormap matplotlib (default: jet)")
    p.add_argument("--dpi", type=int, default=150)
    p.add_argument(
        "--threads",
        type=int,
        default=None,
        help="Número de núcleos para processamento paralelo (padrão: 50%% dos núcleos da máquina)",
    )
    return p.parse_args()


def normalize_unit(unit: str) -> str:
    """Normaliza unidades, removendo expoentes negativos e traduzindo quando aplicável."""
    if unit is None:
        return ""
    u = str(unit).strip()
    if not u:
        return ""

    repl = {
        "s-1": "Hz",
        "s^-1": "Hz",
        "s**-1": "Hz",
        "1/s": "Hz",
        "Hz": "Hz",
        "m s-1": "m/s",
        "m.s-1": "m/s",
        "m*s-1": "m/s",
        "m/s": "m/s",
        "m s^-1": "m/s",
        "m.s^-1": "m/s",
        "degree_true": "graus",
        "degrees_true": "graus",
        "degree": "graus",
        "degrees": "graus",
        "degr": "graus",
    }
    for k, v in repl.items():
        if u.lower() == k.lower():
            return v

    import re

    u2 = u.replace("**", "^")
    m = re.fullmatch(r"\s*([A-Za-zµ]+)\s*[\.\s]?\^?-1\s*", u2)
    if m:
        return f"1/{m.group(1)}"
    m = re.fullmatch(r"\s*([A-Za-zµ]+)\s*[.\s]\s*([A-Za-zµ]+)\s*\^?-1\s*", u2)
    if m:
        base, den = m.group(1), m.group(2)
        if den.lower() == "s" and base.lower() == "m":
            return "m/s"
        return f"{base}/{den}"

    u2 = re.sub(r"\^?-1\b", "/1", u2)
    u2 = u2.replace("/1", "")
    return UNIT_PT.get(u2, u2)


def var_label_pt(var: str, da: xr.DataArray) -> str:
    return VAR_PT.get(var, da.attrs.get("long_name", var))


def time_to_str(t) -> str:
    s = np.datetime_as_string(t, unit="s")
    return s.replace("-", "").replace(":", "") + "Z"


def select_times(ds: xr.Dataset, step_hours: float):
    times = ds["time"].values
    if len(times) == 0:
        return np.array([], dtype=int)
    t0 = times[0].astype("datetime64[s]").astype(np.int64)
    sel = []
    for i, t in enumerate(times):
        sec = t.astype("datetime64[s]").astype(np.int64) - t0
        hr = sec / 3600.0
        if abs(hr - round(hr / step_hours) * step_hours) < 1e-6:
            sel.append(i)
    if not sel:
        sel = list(range(len(times)))
    return np.array(sel, dtype=int)


def robust_limits(da: xr.DataArray):
    vals = da.values
    vals = vals[np.isfinite(vals)]
    if vals.size == 0:
        return 0.0, 1.0
    vmin = float(np.nanpercentile(vals, 2))
    vmax = float(np.nanpercentile(vals, 98))
    if not np.isfinite(vmin) or not np.isfinite(vmax) or vmin == vmax:
        vmin = float(np.nanmin(vals))
        vmax = float(np.nanmax(vals))
    if vmin == vmax:
        vmax = vmin + 1.0
    return vmin, vmax


def _plot_frame(task: dict) -> str:
    """Worker para gerar um frame PNG. Função top-level para multiprocessing."""
    import matplotlib

    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    import numpy as np

    field = np.asarray(task["field"])
    lon = task["lon"]
    lat = task["lat"]
    tlabel = task["tlabel"]
    vmin = task["vmin"]
    vmax = task["vmax"]
    out_png = task["out_png"]
    cmap = task["cmap"]
    dpi = task["dpi"]
    long_name = task["long_name"]
    units = task["units"]
    contours = task.get("contours", False)
    quiver = task.get("quiver")

    fig, ax = plt.subplots(figsize=(10.5, 6.8), constrained_layout=True)
    if lon is not None and lat is not None:
        mesh = ax.pcolormesh(
            lon,
            lat,
            field,
            cmap=cmap,
            vmin=vmin,
            vmax=vmax,
            shading="auto",
        )
        if contours:
            levels = np.linspace(vmin, vmax, 8)
            try:
                ax.contour(lon, lat, field, levels=levels, colors="k", linewidths=0.35, alpha=0.55)
            except Exception:
                pass
        if quiver is not None:
            q = quiver
            step = int(q.get("step", 8))
            sl = (slice(None, None, step), slice(None, None, step))
            qlon = np.asarray(lon)[sl[1]]
            qlat = np.asarray(lat)[sl[0]]
            uu = np.asarray(q["u"])[sl]
            vv = np.asarray(q["v"])[sl]
            mag = np.sqrt(uu ** 2 + vv ** 2)
            mask = np.isfinite(mag) & (mag > 0)
            if np.any(mask):
                ax.quiver(
                    qlon,
                    qlat,
                    np.where(mask, uu, np.nan),
                    np.where(mask, vv, np.nan),
                    color="k",
                    alpha=0.65,
                    scale=q.get("scale"),
                    width=0.0022,
                    headwidth=3.5,
                    headlength=4,
                )
        ax.set_xlabel("Longitude (°)")
        ax.set_ylabel("Latitude (°)")
        ax.set_xlim(float(np.min(lon)), float(np.max(lon)))
        ax.set_ylim(float(np.min(lat)), float(np.max(lat)))
        ax.set_aspect("equal", adjustable="box")
    else:
        mesh = ax.imshow(field, cmap=cmap, vmin=vmin, vmax=vmax, origin="lower", aspect="auto")

    cbar = fig.colorbar(mesh, ax=ax, pad=0.015, fraction=0.035)
    cbar.set_label(f"{long_name} ({units})" if units else long_name)
    ax.set_title(f"{long_name} - {tlabel}", fontsize=12)

    Path(out_png).parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(out_png, dpi=dpi, bbox_inches="tight", pad_inches=0.04)
    plt.close(fig)
    return str(out_png)


def _save_gif(frame_paths: list[Path], gif_path: Path):
    images = [Image.open(p).convert("P", palette=Image.Palette.ADAPTIVE) for p in frame_paths if p.exists()]
    if not images:
        return
    images[0].save(
        gif_path,
        save_all=True,
        append_images=images[1:],
        duration=500,
        loop=0,
        optimize=False,
    )
    for im in images:
        im.close()
    print(f"[gif] {gif_path}")


def plot_var(ds: xr.Dataset, var: str, idxs: np.ndarray, outdir: Path, cmap: str, dpi: int, executor: ProcessPoolExecutor | None):
    da = ds[var]
    vdir = outdir / var
    vdir.mkdir(parents=True, exist_ok=True)

    sample = da.isel(time=idxs) if "time" in da.dims else da
    vmin, vmax = robust_limits(sample)

    lon = ds["longitude"].values if "longitude" in ds.coords else None
    lat = ds["latitude"].values if "latitude" in ds.coords else None
    units = normalize_unit(da.attrs.get("units", ""))
    long_name = var_label_pt(var, da)
    contours = var == "hs"

    tasks = []
    frame_paths = []
    for n, ti in enumerate(idxs):
        if "time" in da.dims:
            field = da.isel(time=ti).values
            tval = ds["time"].values[ti]
            tstr = time_to_str(tval)
            tlabel = np.datetime_as_string(tval, unit="m").replace("T", " ") + " UTC"
        else:
            field = da.values
            tstr = "static"
            tlabel = "estático"

        png = vdir / f"{var}_t{n:03d}_{tstr}.png"
        frame_paths.append(png)
        tasks.append(
            {
                "field": np.asarray(field),
                "lon": lon,
                "lat": lat,
                "tlabel": tlabel,
                "vmin": vmin,
                "vmax": vmax,
                "out_png": str(png),
                "cmap": cmap,
                "dpi": dpi,
                "long_name": long_name,
                "units": units,
                "contours": contours,
            }
        )

    _run_tasks(tasks, executor)
    _save_gif(frame_paths, vdir / f"{var}.gif")


def _run_tasks(tasks: list[dict], executor: ProcessPoolExecutor | None):
    if executor is None or len(tasks) <= 1:
        for task in tasks:
            out = _plot_frame(task)
            print(f"[ok] {out}")
    else:
        futures = {executor.submit(_plot_frame, task): task["out_png"] for task in tasks}
        for fut in as_completed(futures):
            out = fut.result()
            print(f"[ok] {out}")


def plot_hsdir(ds: xr.Dataset, idxs: np.ndarray, outdir: Path, cmap: str, dpi: int, executor: ProcessPoolExecutor | None):
    if "hs" not in ds.data_vars or "dir" not in ds.data_vars:
        print("[aviso] hsdir: variáveis hs/dir não encontradas, pulando.")
        return
    hs = ds["hs"]
    wdir = ds["dir"]  # direção de onde as ondas vêm (graus, clockwise from north)
    vdir = outdir / "hsdir"
    vdir.mkdir(parents=True, exist_ok=True)

    sample = hs.isel(time=idxs) if "time" in hs.dims else hs
    vmin, vmax = robust_limits(sample)
    lon = ds["longitude"].values if "longitude" in ds.coords else None
    lat = ds["latitude"].values if "latitude" in ds.coords else None
    units = normalize_unit(hs.attrs.get("units", "m"))
    long_name = "Altura significativa de ondas e direção média"

    tasks = []
    frame_paths = []
    for n, ti in enumerate(idxs):
        hs_field = hs.isel(time=ti).values
        dir_field = wdir.isel(time=ti).values
        # converter direção "de onde vem" para direção "para onde vai" para os vetores
        to_rad = np.deg2rad((dir_field + 180.0) % 360.0)
        uu = np.sin(to_rad)
        vv = np.cos(to_rad)
        # mascarar onde hs é inválido
        invalid = ~np.isfinite(hs_field) | ~np.isfinite(dir_field)
        uu = np.where(invalid, np.nan, uu)
        vv = np.where(invalid, np.nan, vv)

        tval = ds["time"].values[ti]
        tstr = time_to_str(tval)
        tlabel = np.datetime_as_string(tval, unit="m").replace("T", " ") + " UTC"
        png = vdir / f"hsdir_t{n:03d}_{tstr}.png"
        frame_paths.append(png)
        tasks.append(
            {
                "field": np.asarray(hs_field),
                "lon": lon,
                "lat": lat,
                "tlabel": tlabel,
                "vmin": vmin,
                "vmax": vmax,
                "out_png": str(png),
                "cmap": cmap,
                "dpi": dpi,
                "long_name": long_name,
                "units": units,
                "contours": True,
                "quiver": {"u": uu, "v": vv, "step": 8, "scale": 55},
            }
        )

    _run_tasks(tasks, executor)
    _save_gif(frame_paths, vdir / "hsdir.gif")


def plot_vento(ds: xr.Dataset, idxs: np.ndarray, outdir: Path, cmap: str, dpi: int, executor: ProcessPoolExecutor | None):
    if "uwnd" not in ds.data_vars or "vwnd" not in ds.data_vars:
        print("[aviso] vento: variáveis uwnd/vwnd não encontradas, pulando.")
        return
    uw = ds["uwnd"]
    vw = ds["vwnd"]
    vdir = outdir / "vento"
    vdir.mkdir(parents=True, exist_ok=True)

    # magnitude para limites fixos
    mag_sample = np.sqrt(uw.isel(time=idxs).values ** 2 + vw.isel(time=idxs).values ** 2)
    mag_da = xr.DataArray(mag_sample)
    vmin, vmax = robust_limits(mag_da)

    lon = ds["longitude"].values if "longitude" in ds.coords else None
    lat = ds["latitude"].values if "latitude" in ds.coords else None
    units = normalize_unit(uw.attrs.get("units", "m/s"))
    long_name = "Magnitude e direção do vento"

    tasks = []
    frame_paths = []
    for n, ti in enumerate(idxs):
        uu = uw.isel(time=ti).values
        vv = vw.isel(time=ti).values
        mag = np.sqrt(uu ** 2 + vv ** 2)
        invalid = ~np.isfinite(mag)
        uuq = np.where(invalid, np.nan, uu)
        vvq = np.where(invalid, np.nan, vv)

        tval = ds["time"].values[ti]
        tstr = time_to_str(tval)
        tlabel = np.datetime_as_string(tval, unit="m").replace("T", " ") + " UTC"
        png = vdir / f"vento_t{n:03d}_{tstr}.png"
        frame_paths.append(png)
        tasks.append(
            {
                "field": np.asarray(mag),
                "lon": lon,
                "lat": lat,
                "tlabel": tlabel,
                "vmin": vmin,
                "vmax": vmax,
                "out_png": str(png),
                "cmap": cmap,
                "dpi": dpi,
                "long_name": long_name,
                "units": units,
                "contours": False,
                "quiver": {"u": uuq, "v": vvq, "step": 8, "scale": None},
            }
        )

    _run_tasks(tasks, executor)
    _save_gif(frame_paths, vdir / "vento.gif")


def main() -> None:
    args = parse_args()
    nc = Path(args.nc)
    outdir = Path(args.outdir)
    outdir.mkdir(parents=True, exist_ok=True)

    threads = args.threads
    if threads is None or threads < 1:
        threads = max(1, (os.cpu_count() or 1) // 2)
    print(f"Usando {threads} núcleo(s) para geração de figuras.")

    ds = xr.open_dataset(nc)
    idxs = select_times(ds, args.step_hours)
    print(f"NetCDF: {nc}")
    print(f"Tempos totais: {len(ds.time)} | tempos plotados (step={args.step_hours}h): {len(idxs)}")
    if len(idxs):
        print(
            "Primeiro/último plotado:",
            np.datetime_as_string(ds.time.values[idxs[0]], unit="m"),
            "->",
            np.datetime_as_string(ds.time.values[idxs[-1]], unit="m"),
        )

    vars_ = [v for v in ds.data_vars.keys() if v not in SKIP_VARS]

    executor = ProcessPoolExecutor(max_workers=threads) if threads > 1 else None
    try:
        for var in vars_:
            print(f"== variável: {var} ==")
            plot_var(ds, var, idxs, outdir, args.cmap, args.dpi, executor)

        print("== produto derivado: hsdir ==")
        plot_hsdir(ds, idxs, outdir, args.cmap, args.dpi, executor)

        print("== produto derivado: vento ==")
        plot_vento(ds, idxs, outdir, args.cmap, args.dpi, executor)
    finally:
        if executor is not None:
            executor.shutdown(wait=True)
    ds.close()
    print(f"Concluído. Saída em: {outdir}")


if __name__ == "__main__":
    main()
