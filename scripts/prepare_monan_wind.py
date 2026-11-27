#!/usr/bin/env python3
"""Prepare MONAN wind for WW3 ww3_prnc (LL format) with cropping/merge.

- Accepts one or multiple MONAN NetCDF files (e.g., 3-hourly global files).
- Extracts only u/v wind variables (default u10/v10).
- Crops to WW3 domain before interpolation.
- Interpolates to target WW3 lon/lat grid.
- Writes a single NetCDF with time, latitude, longitude, u10, v10.

This avoids processing full 5GB global files as full grids in memory.

Example:
  python3 scripts/prepare_monan_wind.py \
    --input data/monan_raw/MONAN_*.nc \
    --u u10 --v v10 --lon longitude --lat latitude --time Time \
    --x0 -110 --x1 30 --y0 -80 --y1 30 --dx 0.5 --dy 0.5 \
    --out work/atlantic/wind_monan_latlon.nc
"""
from __future__ import annotations

import argparse
import glob
from pathlib import Path

import numpy as np
import xarray as xr


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser()
    p.add_argument("--input", nargs="+", required=True, help="Input NetCDF file(s) or globs")
    p.add_argument("--u", default="u10")
    p.add_argument("--v", default="v10")
    p.add_argument("--lon", default="longitude")
    p.add_argument("--lat", default="latitude")
    p.add_argument("--time", default="Time", help="Time dim/coord name (MONAN often uses Time)")
    p.add_argument("--x0", type=float, required=True)
    p.add_argument("--x1", type=float, required=True)
    p.add_argument("--y0", type=float, required=True)
    p.add_argument("--y1", type=float, required=True)
    p.add_argument("--dx", type=float, required=True)
    p.add_argument("--dy", type=float, required=True)
    p.add_argument("--out", required=True)
    return p.parse_args()


def expand_inputs(items: list[str]) -> list[Path]:
    out: list[Path] = []
    for item in items:
        matches = sorted(glob.glob(item))
        out.extend(Path(m) for m in matches) if matches else out.append(Path(item))
    seen, uniq = set(), []
    for p in out:
        rp = p.resolve()
        if rp not in seen and p.exists():
            seen.add(rp)
            uniq.append(p)
    if not uniq:
        raise SystemExit(f"No input files found: {items}")
    return uniq


def pick_name(ds: xr.Dataset, wanted: str) -> str:
    names = {k.lower(): k for k in list(ds.coords) + list(ds.data_vars) + list(ds.dims)}
    return names.get(wanted.lower(), wanted)


def normalize_lon(ds: xr.Dataset, lon_name: str) -> xr.Dataset:
    lon = ds[lon_name]
    if float(lon.max()) > 180:
        ds = ds.assign_coords({lon_name: (((lon + 180) % 360) - 180)}).sortby(lon_name)
    return ds


def ensure_unique_coord(ds: xr.Dataset, name: str) -> xr.Dataset:
    """Drop duplicate coordinate values (can appear after lon wrap/normalization)."""
    if name not in ds.coords:
        return ds
    vals = ds[name].values
    _, idx = np.unique(vals, return_index=True)
    if len(idx) != len(vals):
        ds = ds.isel({name: np.sort(idx)})
    return ds


def subset_to_domain(ds: xr.Dataset, lon: str, lat: str, x0, x1, y0, y1, pad=1.0) -> xr.Dataset:
    lon_slice = slice(x0 - pad, x1 + pad)
    lat_vals = ds[lat].values
    lat_slice = slice(y1 + pad, y0 - pad) if lat_vals[0] > lat_vals[-1] else slice(y0 - pad, y1 + pad)
    return ds.sel({lon: lon_slice, lat: lat_slice})


def main() -> None:
    a = parse_args()
    files = expand_inputs(a.input)
    x = np.arange(a.x0, a.x1 + 0.5 * a.dx, a.dx)
    y = np.arange(a.y0, a.y1 + 0.5 * a.dy, a.dy)

    pieces = []
    for f in files:
        with xr.open_dataset(f) as ds0:
            lon = pick_name(ds0, a.lon)
            lat = pick_name(ds0, a.lat)
            tim = pick_name(ds0, a.time)
            uu = pick_name(ds0, a.u)
            vv = pick_name(ds0, a.v)
            missing = [n for n in [uu, vv, lon, lat] if n not in ds0.variables and n not in ds0.coords]
            if missing:
                raise SystemExit(f"{f}: missing {missing}. Available vars: {list(ds0.data_vars)[:40]}")

            keep_coords = [c for c in [lon, lat, tim] if c in ds0.coords or c in ds0.variables]
            ds = ds0[[uu, vv] + [c for c in keep_coords if c not in [uu, vv]]].copy()

        ds = normalize_lon(ds, lon)
        ds = ensure_unique_coord(ds, lon)
        ds = ensure_unique_coord(ds, lat)
        ds = subset_to_domain(ds, lon, lat, a.x0, a.x1, a.y0, a.y1)
        ds = ds.sortby(lat).sortby(lon)
        ds = ensure_unique_coord(ds, lon)
        ds = ensure_unique_coord(ds, lat)

        if tim not in ds.dims:
            if tim in ds.coords:
                ds = ds.expand_dims({tim: [ds[tim].values]})
            else:
                # derive from filename if possible, else NaT
                ds = ds.expand_dims({tim: [np.datetime64("NaT")]})

        ds = ds[[uu, vv]].interp({lon: x, lat: y})
        ds = ds.rename({uu: "u10", vv: "v10", lon: "longitude", lat: "latitude", tim: "time"})
        ds = ds.transpose("time", "latitude", "longitude")
        pieces.append(ds)

    out = xr.concat(pieces, dim="time") if len(pieces) > 1 else pieces[0]
    if "time" in out.coords and out.sizes.get("time", 0) > 1:
        _, idx = np.unique(out["time"].values, return_index=True)
        out = out.isel(time=np.sort(idx)).sortby("time")

    out["u10"].attrs = {"units": "m s-1", "long_name": "eastward_wind_at_10m"}
    out["v10"].attrs = {"units": "m s-1", "long_name": "northward_wind_at_10m"}
    out["latitude"].attrs = {"units": "degrees_north"}
    out["longitude"].attrs = {"units": "degrees_east"}

    enc = {k: {"zlib": True, "complevel": 4, "dtype": "float32"} for k in ["u10", "v10"]}
    if np.issubdtype(out["time"].dtype, np.datetime64):
        enc["time"] = {"units": "days since 1990-01-01 00:00:00", "calendar": "standard"}

    out_path = Path(a.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out.to_netcdf(out_path, encoding=enc)
    print(f"Wrote {out_path} dims={dict(out.dims)}")


if __name__ == "__main__":
    main()
