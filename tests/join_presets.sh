#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# scripts/join_presets.py: preset files made like Premiere's exports (a tree, a root bin, a Presets bin, presets with
# their effects, one in a folder of its own) become one file whose objects have numbers of their own and whose
# references all resolve; presets that Premiere's own preset file has (by PresetUID, or by name, effects and settings,
# in Premiere's layout) and repeats are left out; the --import protocol of the file dialog answers "same", "copy" with
# a "note", "none" or "error".
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
python3 -I - "$tmp" <<'EOF'
import sys
from pathlib import Path

def preset(name, effect, folder=None, params=(), uid=None):
    """params: (ParameterID, CurrentValue) of the effect, in the order of the file; uid: its PresetUID."""
    objs = ['<Tree ObjectID="1" ClassID="t" Version="1"><RootBin ObjectRef="2"/></Tree>',
            '<BinTreeItem ObjectID="2" ClassID="b" Version="4"><Items Version="1"><Item Index="0" ObjectRef="3"/>'
            '</Items><TreeItemBase Version="4"><Name>Root</Name></TreeItemBase></BinTreeItem>']
    first = 6 if folder else 5
    objs.append('<BinTreeItem ObjectID="3" ClassID="b" Version="4"><Items Version="1"><Item Index="0" ObjectRef="%d"/>'
                '</Items><TreeItemBase Version="4"><Name>Presets</Name><Node Version="1"><Properties Version="1">'
                '<HandlerEffects.EffectItemTree.PresetsBin>1</HandlerEffects.EffectItemTree.PresetsBin></Properties>'
                '</Node><Data ObjectRef="4"/></TreeItemBase></BinTreeItem>' % (5 if folder else first))
    objs.append('<EffectBinItem ObjectID="4" ClassID="e" Version="1"><Flavor>1</Flavor></EffectBinItem>')
    if folder:
        objs.append('<BinTreeItem ObjectID="5" ClassID="b" Version="4"><Items Version="1"><Item Index="0" ObjectRef="6"/>'
                    '</Items><TreeItemBase Version="4"><Name>%s</Name></TreeItemBase></BinTreeItem>' % folder)
    props = ('<Node Version="1"><Properties Version="1"><MZ.EffectPresets.PresetUID>%s</MZ.EffectPresets.PresetUID>'
             '</Properties></Node>' % uid if uid else '')
    objs.append('<TreeItem ObjectID="%d" ClassID="i" Version="3"><TreeItemBase Version="4"><Name>%s</Name>%s'
                '<Data ObjectRef="%d"/></TreeItemBase></TreeItem>' % (first, name, props, first + 1))
    objs.append('<FilterPresetItem ObjectID="%d" ClassID="f" Version="2"><FilterPresets Version="1">'
                '<FilterPreset Index="0" ObjectRef="%d"/></FilterPresets></FilterPresetItem>' % (first + 1, first + 2))
    objs.append('<FilterPreset ObjectID="%d" ClassID="p" Version="3"><FilterMatchName>%s</FilterMatchName>'
                '<Component ObjectRef="%d"/></FilterPreset>' % (first + 2, effect, first + 3))
    refs = ''.join('<Param Index="%d" ObjectRef="%d"/>' % (i, first + 4 + i) for i in range(len(params)))
    objs.append('<VideoFilterComponent ObjectID="%d" ClassID="c" Version="8"><MatchName>%s</MatchName>'
                '<Params Version="1">%s</Params></VideoFilterComponent>' % (first + 3, effect, refs))
    for i, (pid, value) in enumerate(params):
        objs.append('<VideoComponentParam ObjectID="%d" ClassID="v" Version="9"><ParameterID>%d</ParameterID>'
                    '<CurrentValue>%s</CurrentValue><StartKeyframe>-91445760000000000,%s,0,0,0,0,0,0</StartKeyframe>'
                    '</VideoComponentParam>' % (first + 4 + i, pid, value, value))
    return ('<?xml version="1.0" encoding="UTF-8"?>\n<PremiereData Version="3">\n\t<Tree ObjectRef="1"/>\n\t'
            + '\n\t'.join(objs) + '\n</PremiereData>\n')

d = Path(sys.argv[1])
(d / 'размытие.prfpset').write_text(preset('размытие', 'AE.S_Blur', params=[(1, '5.'), (2, 'true')]),
                                   encoding='utf-8')
(d / 'shake.prfpset').write_text(preset('шейк', 'AE.S_Shake', params=[(1, '7.')]), encoding='utf-8')
(d / 'glow.prfpset').write_text(preset('свечение', 'AE.S_Glow', uid='0f1e2d3c-aaaa-4bbb-8ccc-123456789abc'),
                                encoding='utf-8')
# what Premiere keeps of presets imported before: its own layout, the parameters in another order and one more; the
# preset of Shake with another setting; the glow preset by its PresetUID, under another name
(d / 'store-blur.prfpset').write_text(preset('размытие', 'AE.S_Blur', params=[(3, '0'), (2, 'true'), (1, '5.')]),
                                      encoding='utf-8')
(d / 'store-shake.prfpset').write_text(preset('шейк', 'AE.S_Shake', params=[(1, '9.')]), encoding='utf-8')
(d / 'store-glow.prfpset').write_text(preset('свечение_1', 'AE.S_Glow', uid='0f1e2d3c-aaaa-4bbb-8ccc-123456789abc'),
                                      encoding='utf-8')
(d / 'zoom.prfpset').write_text(preset('Scale_V1', 'AE.ADBE Geometry2', folder='Gaming Subtitles'), encoding='utf-8')
(d / 'not-xml.prfpset').write_text('just text', encoding='utf-8')
(d / 'doctype.prfpset').write_text('<?xml version="1.0"?><!DOCTYPE x [<!ENTITY a "b">]><PremiereData/>',
                                   encoding='utf-8')
EOF

export PRNUX_PRESET_STORE=none
python3 -I scripts/join_presets.py "$tmp/all.prfpset" "$tmp/размытие.prfpset" "$tmp/shake.prfpset" "$tmp/zoom.prfpset" \
    | grep -q ': 3 presets$'
python3 -I - "$tmp/all.prfpset" <<'EOF'
import sys
import xml.etree.ElementTree as ET
root = ET.parse(sys.argv[1]).getroot()
ids = [e.get('ObjectID') for e in root if e.get('ObjectID')]
assert len(ids) == len(set(ids)), 'object numbers repeat'
refs = {e.get('ObjectRef') for e in root.iter() if e.get('ObjectRef')}
assert refs <= set(ids), 'references without objects: %s' % (refs - set(ids))
objs = {e.get('ObjectID'): e for e in root if e.get('ObjectID')}
presets_bin = objs['3']
items = presets_bin.findall('Items/Item')
assert [i.get('Index') for i in items] == ['0', '1', '2'], [i.get('Index') for i in items]
names = [objs[i.get('ObjectRef')].findtext('TreeItemBase/Name') for i in items]
assert names == ['размытие', 'шейк', 'Gaming Subtitles'], names
assert len(root.findall('Tree')) == 2 and len(root.findall('EffectBinItem')) == 1  # one tree, one Presets bin
matches = sorted(e.text for e in root.iter('MatchName'))
assert matches == ['AE.ADBE Geometry2', 'AE.S_Blur', 'AE.S_Shake'], matches
EOF

# a repeat among the chosen files is left out
python3 -I scripts/join_presets.py "$tmp/twice.prfpset" "$tmp/shake.prfpset" "$tmp/shake.prfpset" |
    grep -q ': 1 presets; left out, as they are there already: шейк$'

# against Premiere's preset file: Blur and Glow are there, Shake (another setting) and Scale_V1 are not
python3 -I scripts/join_presets.py "$tmp/store.prfpset" "$tmp/store-blur.prfpset" "$tmp/store-shake.prfpset" \
    "$tmp/store-glow.prfpset" > /dev/null
PRNUX_PRESET_STORE="$tmp/store.prfpset" python3 -I scripts/join_presets.py "$tmp/new.prfpset" "$tmp/glow.prfpset" \
    "$tmp/размытие.prfpset" "$tmp/shake.prfpset" "$tmp/zoom.prfpset" |
    grep -q ': 2 presets; left out, as they are there already: свечение, размытие$'
python3 -I - "$tmp/new.prfpset" <<'EOF'
import sys
import xml.etree.ElementTree as ET
root = ET.parse(sys.argv[1]).getroot()
ids = [e.get('ObjectID') for e in root if e.get('ObjectID')]
assert len(ids) == len(set(ids)), 'object numbers repeat'
refs = {e.get('ObjectRef') for e in root.iter() if e.get('ObjectRef')}
assert refs <= set(ids), 'references without objects: %s' % (refs - set(ids))
assert set(ids) <= refs, 'objects that nothing refers to: %s' % (set(ids) - refs)
names = sorted(t.findtext('TreeItemBase/Name') for t in root.iter('TreeItem'))
assert names == ['Scale_V1', 'шейк'], names
assert sorted(e.text for e in root.iter('MatchName')) == ['AE.ADBE Geometry2', 'AE.S_Shake']
EOF

# the dialog's protocol: a job folder with the request, an answer in result
job="$tmp/job"
mkdir "$job"
printf '%s\0%s\0' "$tmp/размытие.prfpset" "$tmp/zoom.prfpset" > "$job/request"
PRNUX_JOIN_OUTPUT="$tmp/out" python3 -I scripts/join_presets.py --import "$job"
[ "$(wc -l < "$job/result")" = 1 ]
IFS=$'\t' read -r kind path < "$job/result"
[ "$kind" = copy ] && [ -f "$path" ] && [ "$(dirname "$path")" = "$tmp/out" ]
case "$(basename "$path")" in "2 presets "*.prfpset) ;; *) exit 1 ;; esac
grep -q '<Name>Scale_V1</Name>' "$path"
# one file that Premiere does not have: as it is; with a preset that it has: a copy without it, and a note
printf '%s\0' "$tmp/zoom.prfpset" > "$job/request"
PRNUX_PRESET_STORE="$tmp/store.prfpset" python3 -I scripts/join_presets.py --import "$job"
[ "$(cat "$job/result")" = same ]
printf '%s\0%s\0' "$tmp/размытие.prfpset" "$tmp/zoom.prfpset" > "$job/request"
PRNUX_JOIN_OUTPUT="$tmp/out" PRNUX_PRESET_STORE="$tmp/store.prfpset" python3 -I scripts/join_presets.py --import "$job"
{ IFS=$'\t' read -r kind path; IFS=$'\t' read -r kind2 note; } < "$job/result"
[ "$kind" = copy ] && [ "$kind2" = note ]
[[ $note == "1 of the chosen presets is in the Presets bin already and was left out: размытие" ]]
case "$(basename "$path")" in "1 presets "*.prfpset) ;; *) exit 1 ;; esac
# all of them there already: "none", and the dialog stays
printf '%s\0%s\0' "$tmp/размытие.prfpset" "$tmp/glow.prfpset" > "$job/request"
PRNUX_PRESET_STORE="$tmp/store.prfpset" python3 -I scripts/join_presets.py --import "$job"
IFS=$'\t' read -r kind message < "$job/result"
[ "$kind" = none ] && [[ $message == "All 2 chosen presets are in the Presets bin already: "* ]]

for bad in not-xml doctype; do
    printf '%s\0%s\0' "$tmp/shake.prfpset" "$tmp/$bad.prfpset" > "$job/request"
    rm -f "$job/result"
    PRNUX_JOIN_OUTPUT="$tmp/out" python3 -I scripts/join_presets.py --import "$job" 2> /dev/null
    IFS=$'\t' read -r kind message < "$job/result"
    [ "$kind" = error ] && [[ $message == "$bad.prfpset: "* ]]
done
echo "join_presets: ok"
