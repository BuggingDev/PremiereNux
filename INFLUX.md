# Influx on Adobe 2027

PremiereNux uses NukeAV by default. Try Influx if you need another importer.
Close both editors. Download the [Windows ZIP from Autokroma](https://www.autokroma.com/Influx/Download)
and install 7-Zip on Linux. Use a trusted package and follow the vendor's license terms.

### Premiere only

~~~sh
scripts/install_plugin.sh --influx ~/Downloads/Influx_v1.7.1_Windows.zip
scripts/install_plugin.sh --remove-influx
~~~

The second command removes the managed copy. To install in both editors instead,
keep the two repositories side by side and run from PremiereNux.

~~~sh
python3 -IB ../NuxFX/scripts/nuxlink.py --influx ~/Downloads/Influx_v1.7.1_Windows.zip --dry-run
python3 -IB ../NuxFX/scripts/nuxlink.py --influx ~/Downloads/Influx_v1.7.1_Windows.zip
~~~

The helper extracts five Windows files without launching the installer. It checks the
importer version and file format, keeps NukeAV in place, and refuses to replace existing
unmanaged or changed files. These checks do not authenticate a package. A plug-in runs
with editor privileges. Use the same command with only `--remove-influx` to uninstall from both.

### Which importer?

One isolated Wine run per host with Premiere and After Effects 27.0.1. Four synthetic
two-second 720p30 files contained H.264 with Opus in MP4 and MKV, H.264 with AAC in
MP4, and FFV1 with FLAC in MKV. The Influx trial used .influx aliases of the same files
to select its reader. NukeAV used the original paths. Times cover import only.

| Importer | Premiere median | After Effects median | Audio and video |
| --- | ---: | ---: | --- |
| NukeAV 5.1.4 | 415 ms | 722 ms | 4/4 in each editor |
| Influx 1.7.1 trial | 1,283 ms | 1,092 ms | 4/4 in each editor |
| Influx 1.4.2 | — | — | Disabled itself on both hosts |

These small tests do not measure sustained playback. The trial is time-limited.
A separate After Effects run with ordinary filenames stalled during GPU initialization
on the AAC MP4. Importer selection can vary by extension. Keep the original media and
use NukeAV for the tested formats unless another workflow needs Influx.
