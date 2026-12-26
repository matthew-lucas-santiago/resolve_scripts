import os
import runpy


if os.name == "nt":
  implementation = os.path.join(
    os.environ["APPDATA"], "Still Exporter", "still_grabber.py"
  )
else:
  implementation = os.path.expanduser(
    "~/Library/Application Support/Still Exporter/still_grabber.py"
  )

runpy.run_path(
  implementation,
  init_globals=globals(),
  run_name="__main__",
)
