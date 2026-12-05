#!/usr/bin/env python3
"""Prepare the web flasher for GitHub Pages with mirrored releases and
selected FPGA pull request previews. Runs in GitHub Actions with GH_TOKEN.

    python tools/prepare_pages.py site [number of releases, default 5]
"""
import io
import json
import os
import shutil
import sys
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path

REPO = os.environ.get('GITHUB_REPOSITORY', 'Twotoz/triversity')
API = f'https://api.github.com/repos/{REPO}'
VIDEO_PREVIEWS = {51: 'Chroma', 52: 'Chroma + luma'}
FPGA_ASSETS = {
    f'fpga-{variant}': f"triversity_{variant.replace('-', '_')}.fs"
    for variant in ('lcd', 'lcd-dvr', 'hdmi', 'hdmi-dvr', 'hdmi90', 'lcd-debug', 'hdmi-debug')
}


class DownloadRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        redirected = super().redirect_request(req, fp, code, msg, headers, newurl)
        if redirected and urllib.parse.urlsplit(newurl).hostname != 'api.github.com':
            redirected.remove_header('Authorization')
        return redirected


opener = urllib.request.build_opener(DownloadRedirect())


def get(url, binary=False, accept='application/vnd.github+json'):
    req = urllib.request.Request(url, headers={'Accept': accept,
                                               'Authorization': f"Bearer {os.environ['GH_TOKEN']}"} if os.environ.get('GH_TOKEN') else {})
    with opener.open(req, timeout=60) as r:
        return r.read() if binary else json.load(r)


def mirror_preview(fw, number, label):
    pr = get(f'{API}/pulls/{number}')
    source = pr['head']['repo'] or {}
    if pr['state'] != 'open' or source.get('full_name', '').lower() != REPO.lower():
        return None
    head = pr['head']['sha']
    runs = get(f'{API}/actions/workflows/fpga.yml/runs?event=pull_request&head_sha={head}&per_page=10')
    run = next((r for r in runs['workflow_runs'] if r['head_sha'] == head and
                r['head_branch'] == pr['head']['ref'] and r['head_repository']['full_name'].lower() == REPO.lower()), None)
    if run is None:
        return None

    tag = f'pr-{number}-{head[:7]}'
    assets = []
    d = fw / tag
    for artifact in get(f"{API}/actions/runs/{run['id']}/artifacts")['artifacts']:
        name = FPGA_ASSETS.get(artifact['name'])
        if not name or artifact['expired']:
            continue
        try:
            data = get(f"{API}/actions/artifacts/{artifact['id']}/zip", binary=True)
            with zipfile.ZipFile(io.BytesIO(data)) as archive:
                bitstream = archive.getinfo(name)
                if bitstream.file_size > 16 * 1024 * 1024:
                    raise ValueError('bitstream exceeds 16 MiB')
                data = archive.read(bitstream)
        except (urllib.error.URLError, KeyError, ValueError, zipfile.BadZipFile) as exc:
            print(f'PR #{number} {name} unavailable: {exc}')
            continue
        d.mkdir(exist_ok=True)
        (d / name).write_bytes(data)
        assets.append({'name': name, 'local_url': f'firmware/{tag}/{name}'})
    if assets:
        print('mirrored', tag, len(assets), 'preview bitstreams')
        return {'tag': tag, 'name': f'PR #{number} · {label} · {head[:7]}',
                'preview': True, 'published_at': run['created_at'], 'assets': assets}
    return None


def main():
    site = Path(sys.argv[1] if len(sys.argv) > 1 else 'site')
    keep = int(sys.argv[2]) if len(sys.argv) > 2 else 5
    root = Path(__file__).resolve().parent.parent
    if site.exists():
        shutil.rmtree(site)
    shutil.copytree(root / 'web', site)
    fw = site / 'firmware'
    fw.mkdir()
    out = []
    rels = [r for r in get(f'{API}/releases?per_page=30')
            if r['tag_name'].startswith('triversity-v') and not r['draft']][:keep]
    for r in rels:
        d = fw / r['tag_name']
        d.mkdir()
        assets = []
        for a in r['assets']:
            (d / a['name']).write_bytes(get(a['url'], binary=True, accept='application/octet-stream'))
            assets.append({'name': a['name'], 'local_url': f"firmware/{r['tag_name']}/{a['name']}",
                           'url': a['browser_download_url']})
        out.append({'tag': r['tag_name'], 'name': r['name'], 'published_at': r['published_at'], 'assets': assets})
        print('mirrored', r['tag_name'], len(assets), 'assets')
    for number, label in VIDEO_PREVIEWS.items():
        try:
            preview = mirror_preview(fw, number, label)
        except urllib.error.URLError as exc:
            print(f'PR #{number} preview unavailable: {exc}')
            continue
        if preview:
            out.append(preview)
    (fw / 'releases.json').write_text(json.dumps(out, indent=1))


if __name__ == '__main__':
    main()
