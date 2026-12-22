#!/usr/bin/env python3
"""Render docs/demo.svg, the animated demo shown in the README.

Every screen comes from running the real sshelf against a throwaway HOME with
example hosts (web-01, db-01...; documentation IPs only) and a fake ssh that
prints a canned remote prompt. The -m scene uses a real tmux on a private
socket, so no tmux server of yours is touched. Nothing from your own ~/.ssh,
keyring or scripts is read.

    python3 docs/make-demo.py          # needs bash 4+, tmux

The SVG animates with CSS only, so GitHub shows it in the README.
"""

import html
import os
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
SSHELF = REPO / "sshelf"
COMPLETION = REPO / "completions" / "sshelf.bash"
OUT = REPO / "docs" / "demo.svg"

COLS, ROWS = 92, 24
CHAR_W, LINE_H, FONT = 8.4, 18, 14
PAD_X, PAD_TOP = 16, 40
SCENE_SECONDS = 6.5
TYPE_SECONDS = 1.2           # the command shows alone this long before its output

BG, FG, DIM, GREEN, BLUE, RED, BORDER = (
    "#1e1e2e", "#cdd6f4", "#7f849c", "#a6e3a1", "#89b4fa", "#f38ba8", "#45475a")

SSH_CONFIG = """\
Host bastion
    HostName 192.0.2.1
    User ops
Host web-01 web-02
    HostName 192.0.2.10
    User deploy
Host db-01
    HostName 192.0.2.20
    User admin
"""

SCRIPTS = {
    "backup.sh": "# summary: Back up the shared folder\necho backup\n",
    "prod/deploy.sh": "# summary: Deploy the current release\n# args: VERSION\necho deploy\n",
    "prod/restart-service.sh": ("# summary: Restart a service\n# args: SERVICE [--dry-run]\n"
                                'echo "Restarting $1 on web-01, web-02 (dry run: nothing changed)"\n'),
    "qa/reset-db.sh": "# summary: Load fresh test data\necho reset\n",
}

FAKE_SSH = """#!/usr/bin/env bash
host=${@: -1}
case $host in
    web-*) user=deploy ;; db-*) user=admin ;; *) user=ops ;;
esac
printf '%s@%s:~$ uptime\\n 10:42:07 up 31 days, load: 0.%02d\\n%s@%s:~$ ' \\
    "$user" "$host" "$(( ${#host} * 7 % 60 ))" "$user" "$host"
sleep 600
"""


def build_home(root: Path) -> dict:
    home = root / "home"
    (home / ".ssh").mkdir(parents=True)
    (home / ".ssh" / "config").write_text(SSH_CONFIG)
    for rel, body in SCRIPTS.items():
        path = home / "scripts" / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("#!/usr/bin/env bash\n" + body)
    bindir = home / "bin"
    bindir.mkdir()
    (bindir / "ssh").write_text(FAKE_SSH)
    (bindir / "ssh").chmod(0o755)
    tmuxdir = root / "tmux"
    tmuxdir.mkdir()
    env = {
        "HOME": str(home),
        "XDG_CONFIG_HOME": str(home / ".config"),
        "PATH": f"{bindir}:{os.environ['PATH']}",
        "TMUX_TMPDIR": str(tmuxdir),
        "TERM": "xterm-256color",
        "LANG": os.environ.get("LANG", "C.UTF-8"),
    }
    return env


def run(env, args, stdin=""):
    # One pipe for both streams keeps prompts and script output in terminal order.
    proc = subprocess.run([str(SSHELF), *args], input=stdin, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True, env=env, cwd=env["HOME"], timeout=30)
    return proc.stdout


def with_answers(output: str, answers: list[str]) -> list[str]:
    """Put each answer after its prompt, as a terminal would echo it."""
    lines, it = [], iter(answers)
    for line in output.split("\n"):
        while True:
            for marker in ("quit): ", "[y/N]: ", "none): "):
                cut = line.find(marker)
                if cut != -1:
                    head, line = line[:cut + len(marker)], line[cut + len(marker):]
                    lines.append(head + next(it, ""))
                    break
            else:
                break
        lines.append(line)
    while lines and not lines[-1].strip():
        lines.pop()
    return lines


def scene_menu(env):
    out = run(env, ["-n"], "2\nq\n")
    return {"command": "sshelf", "lines": with_answers(out, ["2", "q"])[:ROWS - 2]}


def scene_args(env):
    out = run(env, ["-n", "-t", "prod"], "2\nnginx --dry-run\ny\n")
    lines = with_answers(out, ["2", "nginx --dry-run", "y"])
    return {"command": "sshelf -t prod", "lines": lines[:ROWS - 2]}


def scene_tab(env):
    script = (f'source "{COMPLETION}"; '
              'COMP_WORDS=(sshelf pass ""); COMP_CWORD=2; _sshelf; printf "%s\\n" "${COMPREPLY[@]}"')
    words = subprocess.run(["bash", "-c", script], capture_output=True, text=True,
                           env=env, timeout=30).stdout.split()
    script2 = (f'source "{COMPLETION}"; '
               'COMP_WORDS=(sshelf -m we); COMP_CWORD=2; _sshelf; printf "%s\\n" "${COMPREPLY[@]}"')
    words2 = subprocess.run(["bash", "-c", script2], capture_output=True, text=True,
                            env=env, timeout=30).stdout.split()
    return {"command": "sshelf pass <Tab><Tab>",
            "lines": ["   ".join(words), "", "$ sshelf -m we<Tab><Tab>", "   ".join(words2)]}


def scene_tmux(env):
    """Run sshelf -m on a private tmux server and draw its window."""
    tmux = ["tmux"]
    hosts = ["web-01", "web-02", "db-01"]
    run(env, ["-m", *hosts])                   # attach fails (no terminal): fine
    subprocess.run(tmux + ["resize-window", "-t", "sshelf", "-x", str(COLS), "-y", str(ROWS - 3)],
                   env=env, timeout=30)
    subprocess.run(tmux + ["select-layout", "-t", "sshelf", "tiled"], env=env, timeout=30,
                   capture_output=True)
    time.sleep(1.5)
    subprocess.run(tmux + ["set-window-option", "-t", "sshelf", "synchronize-panes", "on"],
                   env=env, timeout=30)
    fmt = "#{pane_left} #{pane_top} #{pane_width} #{pane_height} #{@sshelf}"
    panes = []
    listing = subprocess.run(tmux + ["list-panes", "-t", "sshelf", "-F", fmt], capture_output=True,
                             text=True, env=env, timeout=30).stdout
    for row in listing.splitlines():
        left, top, width, height, name = row.split(" ", 4)
        text = subprocess.run(tmux + ["capture-pane", "-p", "-t", f"sshelf:0.{len(panes)}"],
                              capture_output=True, text=True, env=env, timeout=30).stdout
        panes.append({"x": int(left), "y": int(top), "w": int(width), "h": int(height),
                      "name": name, "text": text.rstrip("\n").split("\n")})
    window = subprocess.run(tmux + ["display", "-p", "-t", "sshelf", "#{window_name}"],
                            capture_output=True, text=True, env=env, timeout=30).stdout.strip()
    subprocess.run(tmux + ["kill-server"], env=env, timeout=30)
    return {"command": "sshelf -m web-01 web-02 db-01", "tmux": panes, "window": window}


# --- SVG ---------------------------------------------------------------------

def esc(text: str) -> str:
    return html.escape(text, quote=False)


def text_line(x, row, content, color=FG, weight="normal"):
    y = PAD_TOP + row * LINE_H
    return (f'<text x="{x:.1f}" y="{y}" fill="{color}" font-weight="{weight}" '
            f'xml:space="preserve">{esc(content)}</text>')


def color_for(line: str) -> str:
    stripped = line.strip()
    if line.startswith("sshelf:"):
        return RED
    if "[y/N]" in line:
        return GREEN
    if stripped.startswith("Choose") or "  ·  " in line or stripped.endswith("takes:") or "takes: " in line:
        return BLUE
    return FG


def render_plain(scene):
    parts = [text_line(PAD_X, 0, "$ ", GREEN, "bold"),
             text_line(PAD_X + 2 * CHAR_W, 0, scene["command"], FG, "bold")]
    body = []
    for row, line in enumerate(scene["lines"], start=1):
        if line.startswith("$ "):
            body.append(text_line(PAD_X, row, "$ ", GREEN, "bold"))
            body.append(text_line(PAD_X + 2 * CHAR_W, row, line[2:], FG, "bold"))
        else:
            body.append(text_line(PAD_X, row, line, color_for(line)))
    return parts, body


def render_tmux(scene):
    parts = [text_line(PAD_X, 0, "$ ", GREEN, "bold"),
             text_line(PAD_X + 2 * CHAR_W, 0, scene["command"], FG, "bold")]
    body = []
    top_row = 1
    for pane in scene["tmux"]:
        x0 = PAD_X + pane["x"] * CHAR_W
        y0 = PAD_TOP + (top_row + pane["y"]) * LINE_H - LINE_H + 4
        w, h = pane["w"] * CHAR_W, pane["h"] * LINE_H
        body.append(f'<rect x="{x0 - 3:.1f}" y="{y0:.1f}" width="{w + 6:.1f}" height="{h + 4:.1f}" '
                    f'fill="none" stroke="{BORDER}" stroke-width="1.5" rx="3"/>')
        title_y = top_row + pane["y"]
        body.append(text_line(x0 + CHAR_W, title_y, f" {pane['name']} ", BLUE, "bold"))
        tag_x = x0 + (len(pane["name"]) + 4) * CHAR_W
        body.append(f'<rect x="{tag_x - 2:.1f}" y="{PAD_TOP + title_y * LINE_H - 13}" '
                    f'width="{9 * CHAR_W:.1f}" height="17" fill="{RED}" rx="2"/>')
        body.append(text_line(tag_x + 2, title_y, "SYNC ON", BG, "bold"))
        for i, line in enumerate(pane["text"][: pane["h"] - 1]):
            body.append(text_line(x0, title_y + 1 + i, line[: pane["w"]]))
    status_row = ROWS - 1
    body.append(f'<rect x="0" y="{PAD_TOP + status_row * LINE_H - 14}" width="100%" height="20" '
                f'fill="{GREEN}"/>')
    body.append(text_line(PAD_X, status_row, f"[sshelf] 0:{scene['window']}*", BG, "bold"))
    body.append(text_line(PAD_X + 48 * CHAR_W, status_row,
                          "Ctrl-b S: type into every pane", BG, "bold"))
    return parts, body


def svg(scenes) -> str:
    width = int(PAD_X * 2 + COLS * CHAR_W)
    height = PAD_TOP + ROWS * LINE_H
    total = SCENE_SECONDS * len(scenes)
    css, groups = [], []
    for k, scene in enumerate(scenes):
        start = k * SCENE_SECONDS / total * 100
        typed = (k * SCENE_SECONDS + TYPE_SECONDS) / total * 100
        end = (k + 1) * SCENE_SECONDS / total * 100
        for name, begin in ((f"c{k}", start), (f"o{k}", typed)):
            steps = [f"0% {{opacity:{1 if begin == 0 else 0}}}"]
            if begin > 0:
                steps.append(f"{begin - 0.01:.3f}% {{opacity:0}}")
                steps.append(f"{begin:.3f}% {{opacity:1}}")
            steps.append(f"{end - 0.01:.3f}% {{opacity:1}}")
            if end < 100:
                steps.append(f"{end:.3f}% {{opacity:0}}")
                steps.append("100% {opacity:0}")
            css.append(f"@keyframes {name} {{ {' '.join(steps)} }}")
            css.append(f".{name} {{ animation: {name} {total}s step-end infinite; }}")
        parts, body = render_tmux(scene) if "tmux" in scene else render_plain(scene)
        groups.append(f'<g class="c{k}">{"".join(parts)}</g>')
        groups.append(f'<g class="o{k}">{"".join(body)}</g>')
    dots = "".join(f'<circle cx="{18 + i * 18}" cy="16" r="5.5" fill="{c}"/>'
                   for i, c in enumerate((RED, "#f9e2af", GREEN)))
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" viewBox="0 0 {width} {height}" role="img" aria-label="sshelf demo: the menu, script arguments, Tab completion and -m in tmux">
<style>
text {{ font-family: ui-monospace, 'DejaVu Sans Mono', Menlo, Consolas, monospace; font-size: {FONT}px; }}
{chr(10).join(css)}
</style>
<rect width="100%" height="100%" rx="8" fill="{BG}"/>
{dots}
<text x="{width / 2}" y="20" fill="{DIM}" text-anchor="middle">sshelf demo (example hosts)</text>
{chr(10).join(groups)}
</svg>
"""


def main():
    if not shutil.which("tmux"):
        raise SystemExit("make-demo: tmux is needed for the -m scene")
    with tempfile.TemporaryDirectory(prefix="sshelf-demo.") as tmp:
        env = build_home(Path(tmp))
        scenes = [scene_menu(env), scene_args(env), scene_tab(env), scene_tmux(env)]
    OUT.write_text(svg(scenes))
    print(f"wrote {OUT.relative_to(REPO)} ({len(scenes)} scenes)")


if __name__ == "__main__":
    main()
