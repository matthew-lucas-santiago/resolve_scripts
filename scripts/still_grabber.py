import math
import os
import re
import struct
import subprocess
import sys
import tempfile
import time
import unicodedata
from decimal import Decimal
from pathlib import Path


TITLE = "Still Exporter"
PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"


class ExportError(Exception):
  pass


def initialize_resolve():
  resolve = globals().get("resolve")
  fusion = globals().get("fu") or globals().get("fusion")

  if resolve is None:
    try:
      import DaVinciResolveScript as scripting
      resolve = scripting.scriptapp("Resolve")
    except ImportError as exc:
      raise ExportError(
        "Resolve's Python scripting module is unavailable. "
        "Launch this script from Workspace > Scripts."
      ) from exc

  if resolve is None:
    raise ExportError("Cannot connect to DaVinci Resolve.")

  if fusion is None:
    fusion = resolve.Fusion()

  if fusion is None or fusion.UIManager is None:
    raise ExportError(
      "Resolve's native UIManager is unavailable. "
      "Your Resolve version or edition may require Studio."
    )

  try:
    import bmd
  except ImportError:
    bmd = globals().get("bmd")

  if bmd is None:
    raise ExportError("Resolve's bmd UI dispatcher is unavailable.")

  return resolve, fusion, bmd


def validate_context(resolve):
  manager = resolve.GetProjectManager()
  project = manager.GetCurrentProject() if manager else None

  if project is None:
    raise ExportError("No active project. Open a project first.")

  timeline = project.GetCurrentTimeline()

  if timeline is None:
    raise ExportError("No active timeline. Open a timeline first.")

  if not callable(getattr(project, "ExportCurrentFrameAsStill", None)):
    raise ExportError(
      "This Resolve version does not support "
      "Project.ExportCurrentFrameAsStill."
    )

  return project, timeline


def markers_from_timeline(timeline):
  markers = timeline.GetMarkers() or {}
  result = []

  for key, value in markers.items():
    offset = Decimal(str(key))

    if not offset.is_finite() or offset != offset.to_integral_value():
      raise ExportError(
        "A timeline marker has a non-integral frame offset."
      )

    result.append((int(offset), value or {}))

  return sorted(result, key=lambda item: item[0])


class Timecode:
  def __init__(self, timeline):
    self.start = timeline.GetStartTimecode()
    self.rate = float(timeline.GetSetting("timelineFrameRate"))

    if not math.isfinite(self.rate) or self.rate <= 0:
      raise ExportError("Cannot determine the timeline frame rate.")

    self.nominal = int(round(self.rate))
    self.drop = 0

    if ";" in self.start:
      for rate, nominal, dropped in (
        (30000 / 1001, 30, 2),
        (60000 / 1001, 60, 4),
        (120000 / 1001, 120, 8),
      ):
        if abs(self.rate - rate) < 0.02:
          self.nominal = nominal
          self.drop = dropped
          break

      if not self.drop:
        raise ExportError(
          "Unsupported drop-frame timeline frame rate."
        )

    self.start_frame = self.to_frames(self.start)

  def to_frames(self, value):
    match = re.fullmatch(
      r"(\d{2}):(\d{2}):(\d{2})[:;](\d{2,3})",
      value,
    )

    if not match:
      raise ExportError("Unsupported timecode: {!r}".format(value))

    h, m, s, f = map(int, match.groups())

    if h >= 24 or m >= 60 or s >= 60 or f >= self.nominal:
      raise ExportError("Invalid timecode: " + value)

    if self.drop and m % 10 and s == 0 and f < self.drop:
      raise ExportError("Invalid drop-frame timecode: " + value)

    minutes = h * 60 + m

    return (
      ((h * 3600 + m * 60 + s) * self.nominal + f)
      - self.drop * (minutes - minutes // 10)
    )

  def from_frames(self, frame):
    n = self.nominal
    d = self.drop
    day = n * 86400 - d * (1440 - 144)
    frame %= day

    if d:
      per_minute = n * 60 - d
      per_ten = n * 600 - d * 9
      tens, remainder = divmod(frame, per_ten)
      labels = d * 9 * tens

      if remainder >= d:
        labels += d * ((remainder - d) // per_minute)

      frame += labels

    seconds, f = divmod(frame, n)
    minutes, s = divmod(seconds, 60)
    h, m = divmod(minutes, 60)
    separator = ";" if d else ":"

    return "{:02d}:{:02d}:{:02d}{}{:02d}".format(
      h, m, s, separator, f
    )

  def at_offset(self, offset):
    return self.from_frames(self.start_frame + offset)

  def equivalent(self, left, right):
    return self.to_frames(left) == self.to_frames(right)


def position_playhead(timeline, target, codec, move=True):
  if move and not timeline.SetCurrentTimecode(target):
    raise ExportError(
      "Resolve could not move the playhead to " + target
    )

  deadline = time.monotonic() + 5.0
  stable_since = None

  while time.monotonic() < deadline:
    current = timeline.GetCurrentTimecode()

    if current and codec.equivalent(current, target):
      if stable_since is None:
        stable_since = time.monotonic()

      if time.monotonic() - stable_since >= 0.25:
        return
    else:
      stable_since = None

    time.sleep(0.05)

  raise ExportError("The playhead did not settle at " + target)


def prepare_destination(selection):
  if not selection or not selection.strip():
    raise ExportError("Select a destination folder first.")

  parent = Path(selection).expanduser()

  if not parent.is_absolute():
    raise ExportError("Choose an absolute destination path.")

  target = (
    parent
    if parent.name.casefold() == "stills"
    else parent / "Stills"
  )

  try:
    target.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryFile(dir=str(target)):
      pass
  except OSError as exc:
    raise ExportError(
      "Cannot create or write to the destination:\n{}\n{}".format(
        target, exc
      )
    ) from exc

  return target


def safe_component(value, fallback):
  text = unicodedata.normalize("NFC", str(value or ""))

  text = "".join(
    "_"
    if ch in '<>:"/\\|?*'
    or unicodedata.category(ch).startswith("C")
    else ch
    for ch in text
  ).strip().rstrip(". ")

  if not text:
    text = fallback

  if re.fullmatch(
    r"(?i)(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])",
    text,
  ):
    text = "_" + text

  # Bound UTF-8 length, including multibyte Unicode filenames.
  while len(text.encode("utf-8")) > 80:
    text = text[:-1]

  return text


def filename_stem(timeline_name, marker, index, timecode):
  timeline_name = safe_component(timeline_name, "Timeline")

  if marker is None:
    subject = "Still"
  else:
    name = str(marker.get("name") or "").strip()

    generic = not name or bool(
      re.fullmatch(
        r"(?i)(marker|unnamed|untitled)([\s_-]*\d+)?",
        name,
      )
    )

    subject = (
      "Marker_{:03d}".format(index)
      if generic
      else safe_component(
        name,
        "Marker_{:03d}".format(index),
      )
    )

  return "{}_{}_{}".format(
    timeline_name,
    subject,
    re.sub(r"[:;]", "-", timecode),
  )


def verify_png(path):
  try:
    with path.open("rb") as stream:
      header = stream.read(24)

    if (
      len(header) < 24
      or header[:8] != PNG_SIGNATURE
      or header[12:16] != b"IHDR"
      or not all(struct.unpack(">II", header[16:24]))
    ):
      raise ExportError(
        "Resolve did not produce a valid PNG header."
      )
  except OSError as exc:
    raise ExportError(
      "Resolve did not create the PNG: " + str(exc)
    ) from exc


def capture_png(project, staging_path):
  try:
    result = project.ExportCurrentFrameAsStill(
      str(staging_path)
    )
  except Exception as exc:
    raise ExportError(
      "Still capture failed: " + str(exc)
    ) from exc

  if not result:
    raise ExportError(
      "PNG export failed. Verify this Resolve version supports "
      "current-frame PNG export and that the frame is available."
    )

  verify_png(staging_path)


def publish_without_overwrite(source, destination, stem):
  # Exclusive creation protects against concurrent filename collisions.
  suffix = 1

  while True:
    name = (
      stem
      if suffix == 1
      else "{}_{:03d}".format(stem, suffix)
    )

    target = destination / (name + ".png")

    try:
      output = target.open("xb")
      break
    except FileExistsError:
      suffix += 1

  try:
    with source.open("rb") as incoming, output:
      while True:
        block = incoming.read(1024 * 1024)

        if not block:
          break

        output.write(block)

      output.flush()
      os.fsync(output.fileno())
  except BaseException:
    # Remove only the file this invocation exclusively created.
    output.close()
    target.unlink(missing_ok=True)
    raise

  return target


def open_folder(path):
  if os.name == "nt":
    os.startfile(str(path))
  elif sys.platform == "darwin":
    subprocess.Popen(["open", str(path)])
  else:
    subprocess.Popen(["xdg-open", str(path)])


class StillExporter:
  def __init__(self, resolve, fusion, bmd):
    self.resolve = resolve
    self.fusion = fusion
    self.ui = fusion.UIManager
    self.dispatcher = bmd.UIDispatcher(self.ui)

    self.running = False
    self.cancel_requested = False
    self.destination = None
    self.job = None

    self.create_window()

  def create_window(self):
    ui = self.ui

    self.window = self.dispatcher.AddWindow(
      {
        "ID": "StillExporter",
        "WindowTitle": TITLE,
        "Geometry": [450, 240, 580, 410],
      },
      ui.VGroup(
        {"Spacing": 10},
        [
          ui.Label({"Text": "Capture Mode"}),
          ui.HGroup([
            ui.RadioButton({
              "ID": "Current",
              "Text": "Current Playhead",
              "Checked": True,
              "AutoExclusive": True,
            }),
            ui.RadioButton({
              "ID": "Markers",
              "Text": "Timeline Markers",
              "AutoExclusive": True,
            }),
          ]),
          ui.Label({
            "ID": "MarkerCount",
            "Text": "",
          }),
          ui.Label({
            "Text": "Export Destination · PNG",
          }),
          ui.HGroup([
            ui.LineEdit({
              "ID": "Destination",
              "ReadOnly": True,
              "PlaceholderText": "Select a destination folder",
            }),
            ui.Button({
              "ID": "Browse",
              "Text": "Browse",
              "Weight": 0,
            }),
          ]),
          ui.Label({
            "ID": "FinalPath",
            "Text": "Final export path: —",
            "WordWrap": True,
          }),
          ui.Label({
            "ID": "Progress",
            "Text": "░" * 30 + "  0 / 0",
          }),
          ui.Label({
            "ID": "Status",
            "Text": "Ready.",
            "WordWrap": True,
          }),
          ui.TextEdit({
            "ID": "Details",
            "ReadOnly": True,
            "PlainText": "",
            "Weight": 1,
          }),
          ui.HGroup([
            ui.Button({
              "ID": "OpenFolder",
              "Text": "Open Folder",
              "Enabled": False,
            }),
            ui.Button({
              "ID": "Export",
              "Text": "Export Stills",
            }),
            ui.Button({
              "ID": "Cancel",
              "Text": "Cancel",
            }),
          ]),
        ],
      ),
    )

    self.items = self.window.GetItems()

    self.window.On.StillExporter.Close = self.close
    self.window.On.Cancel.Clicked = self.close
    self.window.On.Browse.Clicked = self.browse
    self.window.On.Export.Clicked = self.start
    self.window.On.OpenFolder.Clicked = self.open_destination
    self.window.On.Markers.Toggled = self.refresh_markers
    self.window.On.Current.Toggled = self.refresh_markers
    self.window.On.StillExporter.ExportNext = self.export_next

    self.refresh_markers()

  def report_error(self, error):
    self.items["Status"].Text = "Error: " + str(error)

  def refresh_markers(self, event=None):
    if not self.items["Markers"].Checked:
      self.items["MarkerCount"].Text = (
        "One still at the current playhead."
      )
      return

    try:
      _, timeline = validate_context(self.resolve)
      count = len(markers_from_timeline(timeline))

      self.items["MarkerCount"].Text = (
        "{} timeline markers detected · {} stills to export".format(
          count, count
        )
      )
    except Exception as exc:
      self.items["MarkerCount"].Text = str(exc)

  def browse(self, event):
    try:
      selected = self.fusion.RequestDir()

      if selected:
        self.destination = prepare_destination(selected)

        self.items["Destination"].Text = str(selected)
        self.items["FinalPath"].Text = (
          "Final export path: " + str(self.destination)
        )
        self.items["OpenFolder"].Enabled = True
        self.items["Status"].Text = "Ready."
    except Exception as exc:
      self.report_error(exc)

  def set_running(self, running):
    self.running = running

    for name in (
      "Export",
      "Browse",
      "Current",
      "Markers",
      "OpenFolder",
    ):
      self.items[name].Enabled = not running

    self.items["OpenFolder"].Enabled = (
      not running and self.destination is not None
    )

    self.items["Cancel"].Text = (
      "Cancel Export" if running else "Close"
    )

  def start(self, event):
    if self.running:
      return

    try:
      project, timeline = validate_context(self.resolve)

      if self.destination is None:
        raise ExportError(
          "Select a destination folder first."
        )

      self.destination = prepare_destination(
        str(self.destination)
      )

      codec = Timecode(timeline)
      original = timeline.GetCurrentTimecode()
      codec.to_frames(original)

      if self.items["Markers"].Checked:
        markers = markers_from_timeline(timeline)

        if not markers:
          raise ExportError("No timeline markers found.")

        tasks = [
          (codec.at_offset(offset), data, index, offset)
          for index, (offset, data) in enumerate(markers, 1)
        ]
      else:
        tasks = [(original, None, 1, None)]

      self.job = {
        "project": project,
        "timeline": timeline,
        "codec": codec,
        "original": original,
        "tasks": tasks,
        "index": 0,
        "success": 0,
        "errors": [],
        "timeline_name": timeline.GetName(),
      }

      self.cancel_requested = False
      self.items["Details"].PlainText = ""

      self.set_running(True)
      self.update_progress()

      self.dispatcher.QueueEvent(
        self.window, "ExportNext", {}
      )
    except Exception as exc:
      self.report_error(exc)

  def update_progress(self):
    job = self.job
    total = len(job["tasks"])
    done = job["index"]
    filled = int(30 * done / total) if total else 0

    self.items["Progress"].Text = (
      "█" * filled
      + "░" * (30 - filled)
      + "  {} / {}".format(done, total)
    )

    self.items["Status"].Text = (
      "Successfully exported: {} · Failed: {}".format(
        job["success"],
        len(job["errors"]),
      )
    )

  def export_next(self, event):
    job = self.job

    if (
      self.cancel_requested
      or job["index"] >= len(job["tasks"])
    ):
      self.finish()
      return

    target, marker, number, offset = (
      job["tasks"][job["index"]]
    )

    try:
      project, timeline = validate_context(self.resolve)

      if (
        project.GetUniqueId()
        != job["project"].GetUniqueId()
        or timeline.GetUniqueId()
        != job["timeline"].GetUniqueId()
      ):
        self.cancel_requested = True

        raise ExportError(
          "Active project or timeline changed; export stopped."
        )

      if offset is not None:
        length = (
          timeline.GetEndFrame() - timeline.GetStartFrame()
        )

        if not 0 <= offset < length:
          raise ExportError(
            "Marker is outside the timeline frame range."
          )

      position_playhead(
        timeline,
        target,
        job["codec"],
        move=marker is not None,
      )

      stem = filename_stem(
        job["timeline_name"],
        marker,
        number,
        target,
      )

      # Resolve writes inside an invocation-owned temporary directory.
      # Sidecars are removed here, never from existing user folders.
      with tempfile.TemporaryDirectory(
        prefix="resolve-still-"
      ) as temporary:
        source = Path(temporary) / "frame.png"
        capture_png(project, source)

        if not job["codec"].equivalent(
          timeline.GetCurrentTimecode(),
          target,
        ):
          raise ExportError(
            "Playhead changed during capture."
          )

        publish_without_overwrite(
          source,
          self.destination,
          stem,
        )

      job["success"] += 1
    except Exception as exc:
      job["errors"].append(
        "{}: {}".format(target, exc)
      )

      self.items["Details"].PlainText = "\n".join(
        job["errors"]
      )
    finally:
      job["index"] += 1
      self.update_progress()

    self.dispatcher.QueueEvent(
      self.window, "ExportNext", {}
    )

  def restore_playhead(self):
    job = self.job

    position_playhead(
      job["timeline"],
      job["original"],
      job["codec"],
      move=True,
    )

  def finish(self):
    job = self.job
    warnings = []

    try:
      self.restore_playhead()
    except Exception as exc:
      warnings.append(
        "Could not restore the original playhead: " + str(exc)
      )
    finally:
      self.set_running(False)

    skipped = len(job["tasks"]) - job["index"]

    heading = (
      "Export Cancelled"
      if self.cancel_requested
      else "Export Complete"
    )

    summary = (
      "{}\n\n"
      "Successfully exported: {} stills\n"
      "Failed: {} stills\n"
      "Not processed: {} stills\n\n"
      "Destination:\n{}"
    ).format(
      heading,
      job["success"],
      len(job["errors"]),
      skipped,
      self.destination,
    )

    if warnings:
      summary += "\n\n" + "\n".join(warnings)

    self.items["Status"].Text = heading

    self.items["Details"].PlainText = summary + (
      "\n\nFailures:\n" + "\n".join(job["errors"])
      if job["errors"]
      else ""
    )

  def open_destination(self, event):
    try:
      if self.destination:
        open_folder(self.destination)
    except Exception as exc:
      self.report_error(
        "Could not open the export folder: " + str(exc)
      )

  def close(self, event):
    if self.running:
      self.cancel_requested = True
      self.items["Status"].Text = (
        "Cancelling after the current frame…"
      )
    else:
      self.dispatcher.ExitLoop()

  def run(self):
    self.window.Show()

    try:
      self.dispatcher.RunLoop()
    finally:
      if self.running and self.job:
        try:
          self.restore_playhead()
        finally:
          self.running = False

      self.window.Hide()


def show_startup_error(message):
  if sys.platform == "darwin":
    script = (
      "on run argv\n"
      'display dialog (item 1 of argv) '
      'with title "Still Exporter" '
      'buttons {"OK"} default button "OK" '
      "with icon stop\n"
      "end run"
    )

    subprocess.run(
      ["osascript", "-e", script, str(message)],
      check=False,
    )
  elif os.name == "nt":
    import ctypes

    ctypes.windll.user32.MessageBoxW(
      0,
      str(message),
      TITLE,
      0x10,
    )
  else:
    print("{}: {}".format(TITLE, message))


def main():
  try:
    resolve, fusion, bmd = initialize_resolve()
    StillExporter(resolve, fusion, bmd).run()
  except Exception as exc:
    show_startup_error(str(exc))


if __name__ == "__main__":
  main()