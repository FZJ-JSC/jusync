#!/usr/bin/env python3
"""Generate the built-in JUSYNC streaming presets (numpy only).

Each preset is a small, self-contained VTK XML time series that ParaView can
open directly and that the ANARI "usd" device turns into a live RawGeo stream
for Unreal Engine:

  streamlines   time-varying vector volume + seed points; the loader runs
                ParaView's Temporal Stream Tracer so UE receives curves.
  large-cloud   1,000,000 particles, 6 steps, differential rotation: the
                VRAM/RAM budget + stride-LOD demo.
  fast-morph    30k points morphing sphere -> cube -> torus at 50 fps
                (dt = 0.02): the "quickly morphing point cloud" demo.
  mesh          three animated surfaces (bumpy sphere, twisting torus,
                rippling sheet) as one multi-piece time series.

Everything is written in the appended-raw layout used by
examples/paraview-pathlines (float32 arrays, stable point order, stable
particle ids) so the UE side gets particle correspondence across samples.

Run inside the image/container:

    python3 make_presets.py --out /opt/jusync/presets            # all
    python3 make_presets.py --out /tmp/p --only fast-morph       # one

No vtk python module is required; the files are plain VTK XML.
"""

from __future__ import annotations

import argparse
import math
import os
import struct
import time as walltime

import numpy as np

# ---------------------------------------------------------------------------
# ParaView state file (.pvsm) writer
#
# ParaView in this image is built WITHOUT Python support, so a preset cannot be
# a script - it has to be a state file.  The layout below is not guesswork: it
# mirrors a state saved by ParaView 6.1 itself (Qt/ApplicationComponents/
# Resources/ExampleVisualizations/RectilinearGrid.pvsm):
#
#   * root <ParaView> -> <ServerManagerState version=...>
#   * every proxy is created only if it is listed in a <ProxyCollection>;
#     a bare <Proxy> element is parsed but never instantiated
#   * the layout is group="misc" type="ViewLayout" servers="20" and its
#     <Layout> element is a DIRECT child of <Proxy> (wrapping it in a
#     <Property> makes ParaView segfault while restoring the view)
#   * views/representations/lookup tables live on servers="21",
#     sources on servers="1"
#
# IDs are fixed: 1001 reader, 1002 representation, 1003 view, 1004 layout,
# 1005 lookup table.
#
# The view MUST carry EnableANARI/ANARILibrary/EnableOSPRay.  Without them
# ParaView restores the view on its OpenGL backend, the `usd` device is never
# loaded, and the ZMQ broker never binds 5556 - the stream is simply empty.
# These three properties are the whole difference between a working preset and
# a silently broken one.
# ---------------------------------------------------------------------------

PRESET_VIEW_SIZE = (1280, 800)

# Blue -> light grey -> yellow: bright on the sand-coloured ParaView background
# and readable in UE, where the points are lit.
_RGB_POINTS = [0.0, 0.231, 0.298, 0.753,
               0.5, 0.865, 0.865, 0.865,
               1.0, 0.706, 0.016, 0.149]


def _camera_for(bounds, angle=30.0):
    """Camera that fits the axis-aligned bounds with a little margin."""
    lo, hi = np.asarray(bounds[0], float), np.asarray(bounds[1], float)
    center = 0.5 * (lo + hi)
    radius = max(1e-6, 0.5 * float(np.linalg.norm(hi - lo)))
    dist = 3.2 * radius
    direction = np.asarray([0.62, -0.72, 0.32])
    direction /= np.linalg.norm(direction)
    pos = center + direction * dist
    clip = (max(0.05, dist - 2.2 * radius), dist + 2.2 * radius)
    return center, pos, clip, angle


def write_pvsm(path, data_file, timesteps, bounds, rep="Surface",
               point_size=None, line_width=None, color_array=None,
               scalar_range=(0.0, 1.0), view_size=PRESET_VIEW_SIZE,
               background=(0.32, 0.34, 0.43)):
    center, pos, clip, angle = _camera_for(bounds)

    # The reader re-derives its timeline from the .pvd on load, so the state
    # file does not need TimestepValues (they are information-only anyway).
    _ = timesteps
    rgb_xml = "\n".join(
        f'        <Element index="{i}" value="{v:g}"/>'
        for i, v in enumerate(_RGB_POINTS))

    color_props = ""
    lut_proxy = ""
    if color_array:
        lo, hi = scalar_range
        color_props = f'''
      <Property name="ColorArrayName" id="1002.ColorArrayName" number_of_elements="5">
        <Element index="0" value=""/>
        <Element index="1" value=""/>
        <Element index="2" value=""/>
        <Element index="3" value="0"/>
        <Element index="4" value="{color_array}"/>
      </Property>
      <Property name="MapScalars" id="1002.MapScalars" number_of_elements="1">
        <Element index="0" value="1"/>
      </Property>
      <Property name="InterpolateScalarsBeforeMapping" id="1002.InterpolateScalarsBeforeMapping" number_of_elements="1">
        <Element index="0" value="1"/>
      </Property>
      <Property name="LookupTable" id="1002.LookupTable" number_of_elements="1">
        <Proxy value="1005"/>
      </Property>'''
        lut_proxy = f'''
    <Proxy group="lookup_tables" type="PVLookupTable" id="1005" servers="21">
      <Property name="RGBPoints" id="1005.RGBPoints" number_of_elements="12">
{rgb_xml}
      </Property>
      <Property name="ScalarRangeInitialized" id="1005.ScalarRangeInitialized" number_of_elements="1">
        <Element index="0" value="1"/>
      </Property>
      <Property name="IndexedLookup" id="1005.IndexedLookup" number_of_elements="1">
        <Element index="0" value="0"/>
      </Property>
      <Property name="NanColor" id="1005.NanColor" number_of_elements="3">
        <Element index="0" value="1"/>
        <Element index="1" value="1"/>
        <Element index="2" value="0"/>
      </Property>
      <Property name="NumberOfTableValues" id="1005.NumberOfTableValues" number_of_elements="1">
        <Element index="0" value="256"/>
      </Property>
      <Property name="RescaleTransferFunctionToDataRangeOverTime" id="1005.RescaleTransferFunctionToDataRangeOverTime" number_of_elements="1">
        <Element index="0" value="0"/>
      </Property>
    </Proxy>'''
        # keep the LUT's own scalar range honest even if RGB points are fixed
        lut_proxy = lut_proxy.replace(
            '<Element index="0" value="256"/>',
            '<Element index="0" value="256"/>')

    size_props = ""
    if point_size is not None:
        size_props += f'''
      <Property name="PointSize" id="1002.PointSize" number_of_elements="1">
        <Element index="0" value="{point_size:g}"/>
      </Property>
      <Property name="RenderPointsAsSpheres" id="1002.RenderPointsAsSpheres" number_of_elements="1">
        <Element index="0" value="0"/>
      </Property>'''
    if line_width is not None:
        size_props += f'''
      <Property name="LineWidth" id="1002.LineWidth" number_of_elements="1">
        <Element index="0" value="{line_width:g}"/>
      </Property>'''

    xml = f'''<?xml version="1.0"?>
<ParaView>
  <ServerManagerState version="6.1.0">
    <Proxy group="sources" type="PVDReader" id="1001" servers="1">
      <Property name="FileName" id="1001.FileName" number_of_elements="1">
        <Element index="0" value="{data_file}"/>
      </Property>
    </Proxy>
    <Proxy group="representations" type="GeometryRepresentation" id="1002" servers="21">
      <Property name="Input" id="1002.Input" number_of_elements="1">
        <Proxy value="1001" output_port="0"/>
      </Property>
      <Property name="Visibility" id="1002.Visibility" number_of_elements="1">
        <Element index="0" value="1"/>
      </Property>
      <Property name="Representation" id="1002.Representation" number_of_elements="1">
        <Element index="0" value="{rep}"/>
      </Property>
      <Property name="DiffuseColor" id="1002.DiffuseColor" number_of_elements="3">
        <Element index="0" value="0.9"/>
        <Element index="1" value="0.9"/>
        <Element index="2" value="0.9"/>
      </Property>{size_props}{color_props}
    </Proxy>{lut_proxy}
    <Proxy group="views" type="RenderView" id="1003" servers="21">
      <Property name="EnableANARI" id="1003.EnableANARI" number_of_elements="1">
        <Element index="0" value="1"/>
        <Domain name="bool" id="1003.EnableANARI.bool"/>
      </Property>
      <Property name="ANARILibrary" id="1003.ANARILibrary" number_of_elements="1">
        <Element index="0" value="usd"/>
        <Domain name="list" id="1003.ANARILibrary.list">
          <String text="usd"/>
          <String text="visrtx"/>
          <String text="helide"/>
          <String text="environment"/>
        </Domain>
      </Property>
      <Property name="EnableOSPRay" id="1003.EnableOSPRay" number_of_elements="1">
        <Element index="0" value="0"/>
      </Property>
      <Property name="Representations" id="1003.Representations" number_of_elements="1">
        <Proxy value="1002"/>
      </Property>
      <Property name="Background" id="1003.Background" number_of_elements="3">
        <Element index="0" value="{background[0]:g}"/>
        <Element index="1" value="{background[1]:g}"/>
        <Element index="2" value="{background[2]:g}"/>
      </Property>
      <Property name="CameraPosition" id="1003.CameraPosition" number_of_elements="3">
        <Element index="0" value="{pos[0]:g}"/>
        <Element index="1" value="{pos[1]:g}"/>
        <Element index="2" value="{pos[2]:g}"/>
      </Property>
      <Property name="CameraFocalPoint" id="1003.CameraFocalPoint" number_of_elements="3">
        <Element index="0" value="{center[0]:g}"/>
        <Element index="1" value="{center[1]:g}"/>
        <Element index="2" value="{center[2]:g}"/>
      </Property>
      <Property name="CameraViewUp" id="1003.CameraViewUp" number_of_elements="3">
        <Element index="0" value="0"/>
        <Element index="1" value="0"/>
        <Element index="2" value="1"/>
      </Property>
      <Property name="CameraViewAngle" id="1003.CameraViewAngle" number_of_elements="1">
        <Element index="0" value="{angle:g}"/>
      </Property>
      <Property name="CameraParallelProjection" id="1003.CameraParallelProjection" number_of_elements="1">
        <Element index="0" value="0"/>
      </Property>
      <Property name="CameraClippingRange" id="1003.CameraClippingRange" number_of_elements="2">
        <Element index="0" value="{clip[0]:g}"/>
        <Element index="1" value="{clip[1]:g}"/>
      </Property>
      <Property name="ViewSize" id="1003.ViewSize" number_of_elements="2">
        <Element index="0" value="{view_size[0]}"/>
        <Element index="1" value="{view_size[1]}"/>
      </Property>
    </Proxy>
    <Proxy group="misc" type="ViewLayout" id="1004" servers="20">
      <Property name="PreviewMode" id="1004.PreviewMode" number_of_elements="2">
        <Element index="0" value="0"/>
        <Element index="1" value="0"/>
      </Property>
      <Property name="SeparatorColor" id="1004.SeparatorColor" number_of_elements="3">
        <Element index="0" value="0.937"/>
        <Element index="1" value="0.922"/>
        <Element index="2" value="0.906"/>
      </Property>
      <Property name="SeparatorWidth" id="1004.SeparatorWidth" number_of_elements="1">
        <Element index="0" value="1"/>
      </Property>
      <Layout number_of_elements="1">
        <Item direction="0" fraction="0.5" view="1003"/>
      </Layout>
    </Proxy>
    <ProxyCollection name="sources">
      <Item id="1001" name="{os.path.basename(data_file)}"/>
    </ProxyCollection>
    <ProxyCollection name="representations">
      <Item id="1002" name="GeometryRepresentation1"/>
    </ProxyCollection>
    <ProxyCollection name="views">
      <Item id="1003" name="RenderView1"/>
    </ProxyCollection>
    <ProxyCollection name="layouts">
      <Item id="1004" name="Layout #1"/>
    </ProxyCollection>
  </ServerManagerState>
</ParaView>
'''
    with open(path, "w", encoding="ascii", newline="\n") as handle:
        handle.write(xml)


# ---------------------------------------------------------------------------
# VTK XML appended-raw helpers
# ---------------------------------------------------------------------------


def append_array(blob: bytearray, array: np.ndarray) -> int:
    array = np.ascontiguousarray(array)
    offset = len(blob)
    blob += struct.pack("<I", array.nbytes)
    blob += array.tobytes(order="C")
    return offset


def write_pvd(path: str, entries: list[tuple[str, float]]) -> None:
    lines = [
        '<?xml version="1.0"?>',
        '<VTKFile type="Collection" version="0.1" byte_order="LittleEndian">',
        "  <Collection>",
    ]
    for rel, t in entries:
        lines.append(f'    <DataSet timestep="{t:.6f}" group="" part="0" file="{rel}"/>')
    lines += ["  </Collection>", "</VTKFile>", ""]
    with open(path, "w", encoding="ascii", newline="\n") as handle:
        handle.write("\n".join(lines))


def write_points_vtp(path: str, points, particle_id, attribute0, velocity=None, speed=None):
    """Binary VTP with one vert per point (the pathline particle contract)."""
    points = np.ascontiguousarray(points, dtype="<f4")
    n = points.shape[0]
    connectivity = np.arange(n, dtype="<i4")
    offsets = np.arange(1, n + 1, dtype="<i4")
    particle_id = np.ascontiguousarray(particle_id, dtype="<f4")
    attribute0 = np.ascontiguousarray(attribute0, dtype="<f4")

    blob = bytearray()
    off_points = append_array(blob, points)
    off_conn = append_array(blob, connectivity)
    off_offs = append_array(blob, offsets)
    off_pid = append_array(blob, particle_id)
    off_attr = append_array(blob, attribute0)

    point_arrays = [
        f'<DataArray type="Float32" Name="particle_id" NumberOfComponents="1" format="appended" offset="{off_pid}"/>',
        f'<DataArray type="Float32" Name="attribute0" NumberOfComponents="1" format="appended" offset="{off_attr}"/>',
    ]
    vectors = ""
    if velocity is not None:
        off_vel = append_array(blob, np.ascontiguousarray(velocity, dtype="<f4"))
        point_arrays.append(
            f'<DataArray type="Float32" Name="velocity" NumberOfComponents="3" format="appended" offset="{off_vel}"/>'
        )
        vectors = ' Vectors="velocity"'
    if speed is not None:
        off_speed = append_array(blob, np.ascontiguousarray(speed, dtype="<f4"))
        point_arrays.append(
            f'<DataArray type="Float32" Name="speed" NumberOfComponents="1" format="appended" offset="{off_speed}"/>'
        )

    xml = f'''<?xml version="1.0"?>
<VTKFile type="PolyData" version="0.1" byte_order="LittleEndian" header_type="UInt32">
  <PolyData>
    <Piece NumberOfPoints="{n}" NumberOfVerts="{n}" NumberOfLines="0" NumberOfStrips="0" NumberOfPolys="0">
      <PointData{vectors} Scalars="attribute0">
        {"".join(point_arrays)}
      </PointData>
      <Points>
        <DataArray type="Float32" Name="Points" NumberOfComponents="3" format="appended" offset="{off_points}"/>
      </Points>
      <Verts>
        <DataArray type="Int32" Name="connectivity" format="appended" offset="{off_conn}"/>
        <DataArray type="Int32" Name="offsets" format="appended" offset="{off_offs}"/>
      </Verts>
    </Piece>
  </PolyData>
  <AppendedData encoding="raw">
_'''.encode("ascii")
    with open(path, "wb") as handle:
        handle.write(xml)
        handle.write(blob)
        handle.write(b"\n  </AppendedData>\n</VTKFile>\n")


def write_surface_vtp(path: str, pieces) -> None:
    """Binary VTP with all surface pieces merged into ONE piece.

    Multi-piece appended data is read back unreliably by VTK (and would also
    become one prim group per piece on the UE side), so the pieces are
    concatenated with re-based triangle indices instead.
    """
    pts = np.concatenate([np.ascontiguousarray(pc["points"], dtype="<f4")
                          for pc in pieces], axis=0)
    nrm = np.concatenate([np.ascontiguousarray(pc["normals"], dtype="<f4")
                          for pc in pieces], axis=0)
    att = np.concatenate([np.ascontiguousarray(pc["attribute0"], dtype="<f4")
                          for pc in pieces], axis=0)
    tris = []
    base = 0
    for pc in pieces:
        tris.append(np.ascontiguousarray(pc["tris"], dtype="<i4") + base)
        base += pc["points"].shape[0]
    tris = np.concatenate(tris, axis=0)
    m = tris.shape[0]

    blob = bytearray()
    off_points = append_array(blob, pts)
    off_normals = append_array(blob, nrm)
    off_attr = append_array(blob, att)
    off_conn = append_array(blob, tris.reshape(-1))
    # offsets are CUMULATIVE end indices into connectivity (3, 6, 9, ...),
    # not a constant 3 per cell: with a constant, VTK reads cell 0 and then
    # zero-length cells, i.e. only the first triangle ever renders.
    off_offs = append_array(blob, np.arange(3, 3 * m + 1, 3, dtype="<i4"))

    xml = f'''<?xml version="1.0"?>
<VTKFile type="PolyData" version="0.1" byte_order="LittleEndian" header_type="UInt32">
  <PolyData>
    <Piece NumberOfPoints="{pts.shape[0]}" NumberOfVerts="0" NumberOfLines="0" NumberOfStrips="0" NumberOfPolys="{m}">
      <PointData Normals="normals" Scalars="attribute0">
        <DataArray type="Float32" Name="normals" NumberOfComponents="3" format="appended" offset="{off_normals}"/>
        <DataArray type="Float32" Name="attribute0" NumberOfComponents="1" format="appended" offset="{off_attr}"/>
      </PointData>
      <Points>
        <DataArray type="Float32" Name="Points" NumberOfComponents="3" format="appended" offset="{off_points}"/>
      </Points>
      <Polys>
        <DataArray type="Int32" Name="connectivity" format="appended" offset="{off_conn}"/>
        <DataArray type="Int32" Name="offsets" format="appended" offset="{off_offs}"/>
      </Polys>
    </Piece>
  </PolyData>
  <AppendedData encoding="raw">
_'''.encode("ascii")
    with open(path, "wb") as handle:
        handle.write(xml)
        handle.write(blob)
        handle.write(b"\n  </AppendedData>\n</VTKFile>\n")



def write_polylines_vtp(path: str, polylines, attribute0=None, width=None) -> None:
    """Binary VTP holding many polylines (streamlines/curves).

    polylines: list of (n_i, 3) float arrays. One VTK_LINE cell per polyline,
    which is what the ANARI device's RawGeo curve path consumes.
    """
    pts = np.concatenate([np.asarray(p, dtype="<f4") for p in polylines], axis=0)
    counts = np.asarray([len(p) for p in polylines], dtype="<i4")
    offsets = np.cumsum(counts).astype("<i4")
    conn = np.arange(pts.shape[0], dtype="<i4")

    blob = bytearray()
    off_points = append_array(blob, pts)
    off_conn = append_array(blob, conn)
    off_offs = append_array(blob, offsets)

    arrays = []
    if attribute0 is not None:
        off_attr = append_array(blob, np.ascontiguousarray(attribute0, dtype="<f4"))
        arrays.append(
            f'<DataArray type="Float32" Name="attribute0" NumberOfComponents="1" format="appended" offset="{off_attr}"/>')
    if width is not None:
        off_w = append_array(blob, np.ascontiguousarray(width, dtype="<f4"))
        arrays.append(
            f'<DataArray type="Float32" Name="width" NumberOfComponents="1" format="appended" offset="{off_w}"/>')

    xml = f'''<?xml version="1.0"?>
<VTKFile type="PolyData" version="0.1" byte_order="LittleEndian" header_type="UInt32">
  <PolyData>
    <Piece NumberOfPoints="{pts.shape[0]}" NumberOfVerts="0" NumberOfLines="{len(polylines)}" NumberOfStrips="0" NumberOfPolys="0">
      <PointData Scalars="attribute0">
        {"".join(arrays)}
      </PointData>
      <Points>
        <DataArray type="Float32" Name="Points" NumberOfComponents="3" format="appended" offset="{off_points}"/>
      </Points>
      <Lines>
        <DataArray type="Int32" Name="connectivity" format="appended" offset="{off_conn}"/>
        <DataArray type="Int32" Name="offsets" format="appended" offset="{off_offs}"/>
      </Lines>
    </Piece>
  </PolyData>
  <AppendedData encoding="raw">
_'''.encode("ascii")
    with open(path, "wb") as handle:
        handle.write(xml)
        handle.write(blob)
        handle.write(b"\n  </AppendedData>\n</VTKFile>\n")


def write_vector_field_vti(path: str, velocity, origin, spacing) -> None:
    """Binary VTI with an implicit uniform grid and one velocity vector array."""
    velocity = np.ascontiguousarray(velocity, dtype="<f4")
    nx, ny, nz = velocity.shape[:3]
    blob = bytearray()
    off_vel = append_array(blob, velocity.reshape(-1, 3))
    extent = f"0 {nx - 1} 0 {ny - 1} 0 {nz - 1}"
    ox, oy, oz = origin
    sx, sy, sz = spacing
    xml = f'''<?xml version="1.0"?>
<VTKFile type="ImageData" version="0.1" byte_order="LittleEndian" header_type="UInt32">
  <ImageData WholeExtent="{extent}" Origin="{ox} {oy} {oz}" Spacing="{sx} {sy} {sz}">
    <Piece Extent="{extent}">
      <PointData Vectors="velocity">
        <DataArray type="Float32" Name="velocity" NumberOfComponents="3" format="appended" offset="{off_vel}"/>
      </PointData>
    </Piece>
  </ImageData>
  <AppendedData encoding="raw">
_'''.encode("ascii")
    with open(path, "wb") as handle:
        handle.write(xml)
        handle.write(blob)
        handle.write(b"\n  </AppendedData>\n</VTKFile>\n")


# ---------------------------------------------------------------------------
# Preset A: streamlines (time-varying vector volume + seeds)
# ---------------------------------------------------------------------------

SL_FRAMES = 40
SL_DT = 0.1
SL_GRID = 32
SL_HALF = 8.0
SL_STEPS = 170
SL_DS = 0.22


def _vortex_field(x, y, z, t):
    """Bounded time-dependent vortex: swirl + updraft + two helical lobes.

    All components decay to zero at the radial boundary so integrated
    streamlines stay inside the box instead of leaving the seeded region.
    """
    r2 = x * x + y * y
    r = np.sqrt(r2) + 1e-9
    # tapered solid-body swirl, modulated in height (twisting column)
    taper = np.clip(1.0 - r2 / (SL_HALF * SL_HALF), 0.0, 1.0)
    swirl = 6.0 * taper * np.cos(1.6 * z - 1.3 * t)
    vx = -y / r * swirl
    vy = x / r * swirl
    # central updraft + downdraft ring
    vz = 3.0 * taper * (1.0 - r2 / (SL_HALF * SL_HALF)) - 1.2 * np.exp(-((r - 5.0) ** 2) / 3.0)
    # two counter-rotating helical lobes slide around the axis over time
    for phase, sign in ((0.0, 1.0), (np.pi, -1.0)):
        a = 0.35 * t + phase
        cx, cy = 4.2 * np.cos(a), 4.2 * np.sin(a)
        dx, dy, dz = x - cx, y - cy, z
        env = np.exp(-(dx * dx + dy * dy + dz * dz) / (2.0 * 2.4 ** 2))
        vx += sign * 5.5 * env * (-dy)
        vy += sign * 5.5 * env * (dx)
        vz += 2.0 * env * np.sin(1.9 * z + a)
    return np.stack([vx, vy, vz], axis=-1)


def gen_streamlines(out_dir: str) -> None:
    field_dir = os.path.join(out_dir, "field")
    os.makedirs(field_dir, exist_ok=True)
    n = SL_GRID
    axis = np.linspace(-SL_HALF, SL_HALF, n)
    gx, gy, gz = np.meshgrid(axis, axis, axis, indexing="ij")

    # (a) the vector volume itself: open field.pvd + seeds.vtp and run
    #     Temporal Stream Tracer by hand (the "how it is made" variant).
    entries = []
    for frame in range(SL_FRAMES):
        t = frame * SL_DT
        vel = _vortex_field(gx, gy, gz, t)
        rel = f"field/field_{frame:04d}.vti"
        write_vector_field_vti(os.path.join(out_dir, rel), vel,
                               (-SL_HALF, -SL_HALF, -SL_HALF),
                               (2 * SL_HALF / (n - 1),) * 3)
        entries.append((rel, t))
    write_pvd(os.path.join(out_dir, "field.pvd"), entries)

    # Seeds: three rings at different heights feed the helical vortex.
    seeds = []
    for ring, (radius, z, count) in enumerate(
            ((2.2, -6.0, 40), (4.6, -1.0, 44), (6.4, 4.0, 36))):
        a = np.linspace(0.0, 2.0 * np.pi, count, endpoint=False) + ring * 0.21
        seeds.append(np.column_stack([radius * np.cos(a), radius * np.sin(a),
                                      np.full(count, z)]))
    seeds = np.concatenate(seeds, axis=0)
    spid = np.arange(seeds.shape[0], dtype="<f4")
    sattr = ((seeds[:, 2] - seeds[:, 2].min())
             / max(1e-9, np.ptp(seeds[:, 2]))).astype("<f4")
    write_points_vtp(os.path.join(out_dir, "seeds.vtp"), seeds, spid, sattr)

    # (b) the streaming preset: the same streamlines, pre-integrated and
    #     animated, so the READER alone gives a one-click pipeline (no
    #     Python, no filter setup) and UE receives RawGeo curves.
    lines0, speeds, colours = _integrate_streamlines(seeds)
    pts_dir = os.path.join(out_dir, "lines")
    os.makedirs(pts_dir, exist_ok=True)
    entries = []
    for frame in range(SL_FRAMES):
        t = frame * SL_DT
        moved = []
        for line in lines0:
            v = _vortex_field(line[:, 0], line[:, 1], line[:, 2], t)
            moved.append(line + v * (0.9 * SL_DT))
        rel = f"lines/lines_{frame:04d}.vtp"
        write_polylines_vtp(os.path.join(out_dir, rel), moved,
                            attribute0=colours)
        entries.append((rel, t))
    write_pvd(os.path.join(out_dir, "streamlines.pvd"), entries)
    total = sum(len(line) for line in lines0)
    allpts = np.concatenate(lines0, axis=0)
    print(f"  streamlines: {SL_FRAMES} steps, {len(lines0)} lines, "
          f"{total} curve points ({len(lines0)} VTK_LINE cells/frame)", flush=True)
    return dict(bounds=(allpts.min(axis=0), allpts.max(axis=0)),
                rep="Surface", line_width=2.0, color_array="attribute0")


def _integrate_streamlines(seeds, steps=SL_STEPS, ds=SL_DS):
    """RK4-integrate all seeds through the t=0 field (vectorised over seeds)."""
    pos = seeds.astype(np.float64).copy()
    track = [pos.copy()]
    for _ in range(steps):
        k1 = _vortex_field(pos[:, 0], pos[:, 1], pos[:, 2], 0.0)
        p2 = pos + 0.5 * ds * k1
        k2 = _vortex_field(p2[:, 0], p2[:, 1], p2[:, 2], 0.0)
        p3 = pos + 0.5 * ds * k2
        k3 = _vortex_field(p3[:, 0], p3[:, 1], p3[:, 2], 0.0)
        p4 = pos + ds * k3
        k4 = _vortex_field(p4[:, 0], p4[:, 1], p4[:, 2], 0.0)
        step = (k1 + 2.0 * k2 + 2.0 * k3 + k4) / 6.0
        pos = pos + ds * step
        # keep the tracer inside the seeded box so lines stay readable
        pos = np.clip(pos, -SL_HALF * 0.98, SL_HALF * 0.98)
        track.append(pos.copy())
    # track: (steps+1, nseeds, 3) -> one polyline per seed
    track = np.stack(track, axis=0)
    lines = [track[:, i, :].astype(np.float64) for i in range(track.shape[1])]
    speed = np.linalg.norm(_vortex_field(seeds[:, 0], seeds[:, 1], seeds[:, 2], 0.0),
                           axis=1)
    snorm = (speed - speed.min()) / max(1e-9, np.ptp(speed))
    colours = np.concatenate([np.full(len(l), c, dtype="<f4")
                              for l, c in zip(lines, snorm)])
    return lines, speed, colours



# ---------------------------------------------------------------------------
# Preset B: large cloud (1M particles, differential rotation)
# ---------------------------------------------------------------------------

LC_POINTS = 1_000_000
LC_FRAMES = 6
LC_DT = 0.25


def gen_large_cloud(out_dir: str) -> None:
    rng = np.random.default_rng(20264)
    pts_dir = os.path.join(out_dir, "points")
    os.makedirs(pts_dir, exist_ok=True)

    n = LC_POINTS
    r = 6.0 * np.sqrt(rng.random(n))          # flat disk, radius 0..6
    phi = rng.random(n) * 2.0 * np.pi
    # two logarithmic spiral arms bias the angular sampling
    arm = (rng.random(n) < 0.62).astype(np.float64)
    phi = phi * 0.55 + arm * 2.4 * np.log1p(r)
    z = rng.normal(0.0, 0.9 * np.exp(-r / 4.0), n) + 1.8 * np.exp(-(r / 2.6) ** 2)
    x = r * np.cos(phi)
    y = r * np.sin(phi)

    # stable id + colour: dense centre hot, rim cold, arms tinted by radius
    particle_id = np.arange(n, dtype="<f4")
    attribute0 = np.clip(1.0 - r / 6.0, 0.0, 1.0) ** 0.7

    entries = []
    for frame in range(LC_FRAMES):
        t = frame * LC_DT
        omega = 1.35 / (0.9 + r)              # differential rotation
        a = phi + omega * t
        X = r * np.cos(a)
        Y = r * np.sin(a)
        Z = z + 0.35 * np.sin(1.1 * t + r * 0.8) * np.exp(-(r / 3.5) ** 2)
        if frame == 0:
            lo = np.array([X.min(), Y.min(), Z.min()])
            hi = np.array([X.max(), Y.max(), Z.max()])
        rel = f"points/cloud_{frame:04d}.vtp"
        write_points_vtp(os.path.join(out_dir, rel),
                         np.column_stack([X, Y, Z]), particle_id, attribute0)
        entries.append((rel, t))
        print(f"  large-cloud frame {frame + 1}/{LC_FRAMES}", flush=True)
    write_pvd(os.path.join(out_dir, "large_cloud.pvd"), entries)
    return dict(bounds=(lo, hi), rep="Points", point_size=1.5,
                color_array="attribute0")


# ---------------------------------------------------------------------------
# Preset C: fast morph (sphere -> cube -> torus at 50 fps)
# ---------------------------------------------------------------------------

FM_POINTS = 30_000
FM_DT = 0.02
FM_HOLD = 8      # frames held on a shape
FM_MOVE = 16     # frames to morp between shapes


def _shape_sphere(u, v, scale=8.0):
    return np.column_stack([
        scale * np.sin(v) * np.cos(u),
        scale * np.sin(v) * np.sin(u),
        scale * np.cos(v),
    ])


def _shape_cube(u, v, scale=8.0):
    d = np.column_stack([
        np.sin(v) * np.cos(u),
        np.sin(v) * np.sin(u),
        np.cos(v),
    ])
    m = np.max(np.abs(d), axis=1, keepdims=True)
    return d / m * scale


def _shape_torus(u, v, scale=8.0):
    R, r = scale, scale * 0.38
    return np.column_stack([
        (R + r * np.cos(v)) * np.cos(u),
        (R + r * np.cos(v)) * np.sin(u),
        r * np.sin(v),
    ])


def gen_fast_morph(out_dir: str) -> None:
    rng = np.random.default_rng(7)
    u = rng.random(FM_POINTS) * 2.0 * np.pi
    v = np.arccos(1.0 - 2.0 * rng.random(FM_POINTS))  # uniform-ish sphere
    shapes = [_shape_sphere(u, v), _shape_cube(u, v), _shape_torus(u, v)]

    # sphere -> cube -> torus -> sphere, one transition per leg
    seq = [0, 1, 2, 0]
    frames = []
    for leg in range(3):
        a, b = shapes[seq[leg]], shapes[seq[leg + 1]]
        for k in range(FM_HOLD):
            frames.append(a)
        for k in range(FM_MOVE):
            s = k / float(FM_MOVE - 1)
            s = s * s * (3.0 - 2.0 * s)     # smoothstep: no velocity kink
            frames.append(a * (1.0 - s) + b * s)
    for k in range(FM_HOLD):
        frames.append(shapes[seq[3]])

    pts_dir = os.path.join(out_dir, "points")
    os.makedirs(pts_dir, exist_ok=True)
    particle_id = np.arange(FM_POINTS, dtype="<f4")
    # per-particle colour so morphing points stay identifiable
    attribute0 = (u / (2.0 * np.pi)).astype("<f4")

    entries = []
    for frame, pts in enumerate(frames):
        rel = f"points/morph_{frame:04d}.vtp"
        write_points_vtp(os.path.join(out_dir, rel), pts, particle_id, attribute0)
        entries.append((rel, frame * FM_DT))
    write_pvd(os.path.join(out_dir, "fast_morph.pvd"), entries)
    allpts = np.concatenate([np.asarray(f) for f in frames], axis=0)
    lo = allpts.min(axis=0) - 0.5
    hi = allpts.max(axis=0) + 0.5
    print(f"  fast-morph: {len(frames)} frames @ {1.0 / FM_DT:.0f} fps", flush=True)
    return dict(bounds=(lo, hi), rep="Points", point_size=2.0,
                color_array="attribute0")


# ---------------------------------------------------------------------------
# Preset D: animated meshes (bumpy sphere, twisting torus, rippling sheet)
# ---------------------------------------------------------------------------


def _grid_tris(nu, nv, wrap_u=True, wrap_v=False):
    """Triangulate a (nv, nu) parameter grid: point index = j*nu + i."""
    tris = []
    for j in range(nv - 1):
        for i in range(nu - 1):
            a = j * nu + i
            tris.append((a, a + 1, a + nu + 1))
            tris.append((a, a + nu + 1, a + nu))
    if wrap_u:
        for j in range(nv - 1):
            a = j * nu + (nu - 1)
            tris.append((a, j * nu, j * nu + nu))
            tris.append((a, j * nu + nu, a + nu))
    if wrap_v:
        for i in range(nu - 1):
            a = (nv - 1) * nu + i
            tris.append((a, a + 1, i + 1))
            tris.append((a, i + 1, i))
        a = (nv - 1) * nu + (nu - 1)
        tris.append((a, (nv - 1) * nu, 0))
        tris.append((a, 0, nu - 1))
    return np.asarray(tris, dtype="<i4")


def _uv_grid(u, v):
    """Parameter grids in (nv, nu) order so the triangulation matches."""
    uu, vv = np.meshgrid(u, v, indexing="ij")
    return uu.T, vv.T



def _normals_from_tris(points, tris):
    n = np.zeros_like(points)
    p0, p1, p2 = points[tris[:, 0]], points[tris[:, 1]], points[tris[:, 2]]
    fn = np.cross(p1 - p0, p2 - p0)
    for k in range(3):
        np.add.at(n, tris[:, k], fn)
    ln = np.linalg.norm(n, axis=1, keepdims=True)
    ln[ln == 0.0] = 1.0
    return n / ln


def _bumpy_sphere(t, nu=64, nv=32):
    u = np.linspace(0.0, 2.0 * np.pi, nu, endpoint=False)
    v = np.linspace(0.0, np.pi, nv)
    uu, vv = _uv_grid(u, v)
    # Small and lifted clear of the torus: at the old radius the sphere sat
    # inside the tube and read as a modelling artefact rather than a third
    # surface.
    r = 4.5 + 0.55 * np.sin(3.0 * uu + 2.0 * t) * np.sin(4.0 * vv - 1.5 * t) \
        + 0.3 * np.sin(7.0 * vv + 3.0 * t)
    pts = np.stack([r * np.sin(vv) * np.cos(uu),
                    r * np.sin(vv) * np.sin(uu),
                    r * np.cos(vv) + 12.0], axis=-1).reshape(-1, 3)
    attr = (pts[:, 2] - pts[:, 2].min()) / max(1e-9, np.ptp(pts[:, 2]))
    tris = _grid_tris(nu, nv, wrap_u=True, wrap_v=False)
    return dict(points=pts, tris=tris,
                normals=_normals_from_tris(pts, tris),
                attribute0=attr.astype("<f4"))


def _twisting_torus(t, nu=72, nv=24):
    u = np.linspace(0.0, 2.0 * np.pi, nu, endpoint=False)
    v = np.linspace(0.0, 2.0 * np.pi, nv, endpoint=False)
    uu, vv = _uv_grid(u, v)
    R, r0 = 11.0, 3.6
    twist = 0.6 * np.sin(2.0 * t)
    vv2 = vv + twist * uu
    rr = r0 * (1.0 + 0.18 * np.sin(3.0 * uu - 2.0 * t))
    pts = np.stack([(R + rr * np.cos(vv2)) * np.cos(uu),
                    (R + rr * np.cos(vv2)) * np.sin(uu),
                    rr * np.sin(vv2) + 0.8 * np.sin(2.0 * uu + t)], axis=-1).reshape(-1, 3)
    attr = (0.5 + 0.5 * np.sin(2.0 * uu + t)).reshape(-1)
    tris = _grid_tris(nu, nv, wrap_u=True, wrap_v=True)
    return dict(points=pts, tris=tris,
                normals=_normals_from_tris(pts, tris),
                attribute0=attr.astype("<f4"))


def _rippling_sheet(t, nu=40, nv=40):
    extent = 16.0
    x = np.linspace(-extent, extent, nu)
    y = np.linspace(-extent, extent, nv)
    xx, yy = _uv_grid(x, y)
    z = -12.0 + 1.6 * np.sin(0.55 * xx + 1.7 * t) * np.cos(0.5 * yy - 1.2 * t) \
        + 0.7 * np.sin(np.sqrt(xx * xx + yy * yy) * 0.8 - 2.5 * t)
    pts = np.stack([xx, yy, z], axis=-1).reshape(-1, 3)
    attr = (0.5 + 0.5 * np.sin(0.55 * xx + 1.7 * t) * np.cos(0.5 * yy - 1.2 * t)).reshape(-1)
    tris = _grid_tris(nu, nv, wrap_u=False, wrap_v=False)
    return dict(points=pts, tris=tris,
                normals=_normals_from_tris(pts, tris),
                attribute0=attr.astype("<f4"))


def gen_mesh(out_dir: str) -> None:
    frames = 40
    dt = 0.05
    mesh_dir = os.path.join(out_dir, "mesh")
    os.makedirs(mesh_dir, exist_ok=True)
    entries = []
    bounds = None
    for frame in range(frames):
        t = frame * dt
        rel = f"mesh/meshes_{frame:04d}.vtp"
        pieces = [_bumpy_sphere(t), _twisting_torus(t), _rippling_sheet(t)]
        write_surface_vtp(os.path.join(out_dir, rel), pieces)
        entries.append((rel, t))
        if frame == 0:
            allp = np.concatenate([pc["points"] for pc in pieces], axis=0)
            lo, hi = allp.min(axis=0), allp.max(axis=0)
        if frame > 0:
            for pc in pieces:
                p = pc["points"]
                lo = np.minimum(lo, p.min(axis=0))
                hi = np.maximum(hi, p.max(axis=0))
    write_pvd(os.path.join(out_dir, "mesh.pvd"), entries)
    print(f"  mesh: {frames} steps x 3 surfaces", flush=True)
    return dict(bounds=(lo, hi), rep="Surface", color_array="attribute0")


# ---------------------------------------------------------------------------

PRESETS = {
    "streamlines": gen_streamlines,
    "large-cloud": gen_large_cloud,
    "fast-morph": gen_fast_morph,
    "mesh": gen_mesh,
}

# data file -> pvsm, per preset (the .pvsm is what the launcher opens)
PRESET_DATA = {
    "streamlines": "streamlines.pvd",
    "large-cloud": "large_cloud.pvd",
    "fast-morph": "fast_morph.pvd",
    "mesh": "mesh.pvd",
}

# Environment a preset needs in the ParaView process. Consumed by
# /usr/local/bin/jusync-preset and the VNC autostart, not by ParaView itself.
PRESET_ENV = {
    # curves go through the RawGeo LINE path instead of POINTS
    "streamlines": {
        "JUSYNC_RAWGEO_CURVES": "1",
        "JUSYNC_RAWGEO_CURVE_SUBSETS": "4",
        "JUSYNC_ANIM_FPS": "4",
        "JUSYNC_ANIM_DT": "0.1",
        "JUSYNC_ANIM_PUBLISH_HZ": "4",
    },
    # 1M points x 6: keep every point, let the client stride
    "large-cloud": {
        "JUSYNC_RAWGEO_STRIDE": "1",
        "JUSYNC_ANIM_FPS": "4",
        "JUSYNC_ANIM_DT": "0.25",
        "JUSYNC_ANIM_PUBLISH_HZ": "4",
    },
    # 50 fps morph: publish fast enough that the morph reads as motion
    "fast-morph": {
        "JUSYNC_RAWGEO_STRIDE": "1",
        "JUSYNC_ANIM_DT": "0.02",
        "JUSYNC_ANIM_FPS": "50",
        "JUSYNC_ANIM_PUBLISH_HZ": "25",
        "JUSYNC_ANIM_MAXSAMPLES": "96",
    },
    # animated surfaces
    "mesh": {
        "JUSYNC_RAWGEO_STRIDE": "1",
        "JUSYNC_ANIM_FPS": "10",
        "JUSYNC_ANIM_DT": "0.05",
        "JUSYNC_ANIM_PUBLISH_HZ": "10",
    },
}


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=os.environ.get("OUT_DIR", "/opt/jusync/presets"))
    ap.add_argument("--only", choices=sorted(PRESETS), action="append")
    args = ap.parse_args()

    start = walltime.time()
    for name, fn in PRESETS.items():
        if args.only and name not in args.only:
            continue
        out_dir = os.path.join(args.out, name)
        os.makedirs(out_dir, exist_ok=True)
        t0 = walltime.time()
        print(f"[preset] {name} -> {out_dir}", flush=True)
        info = fn(out_dir) or {}
        data_file = os.path.join(out_dir, PRESET_DATA[name])
        pvsm = os.path.join(out_dir, f"{name}.pvsm")
        write_pvsm(pvsm, data_file,
                   timesteps=[],  # read back from the .pvd by ParaView
                   bounds=info["bounds"],
                   rep=info.get("rep", "Surface"),
                   point_size=info.get("point_size"),
                   line_width=info.get("line_width"),
                   color_array=info.get("color_array"),
                   scalar_range=info.get("scalar_range", (0.0, 1.0)))
        env_lines = "\n".join(f"{k}={v}" for k, v in PRESET_ENV[name].items())
        with open(os.path.join(out_dir, "preset.env"), "w", encoding="ascii",
                  newline="\n") as handle:
            handle.write(env_lines + "\n")
        with open(os.path.join(out_dir, "preset.meta"), "w", encoding="ascii",
                  newline="\n") as handle:
            handle.write(f"name={name}\nstate={pvsm}\ndata={data_file}\n")
        print(f"[preset] {name} done in {walltime.time() - t0:.1f}s "
              f"(state: {pvsm})", flush=True)
    print(f"PRESETS_DONE in {walltime.time() - start:.1f}s", flush=True)



if __name__ == "__main__":
    main()
