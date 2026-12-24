#!/usr/bin/env python3
"""lock.json の依存グラフから、シャード間で依存が生じないようにビルドを分割する。

ビルド単位は pkgbase（1 回の makepkg が pkgbase 内の全 pkgname を同時にビルドする）。
lock.json の deps は「lock 内のパッケージだけを残した」依存辺なので、
その弱連結成分を丸ごと 1 シャードに割り当てれば、シャード間に依存関係が存在しなくなる:

  - シャード同士を needs で順序付ける必要がない（matrix で完全並列）
  - 依存パッケージは必ず同じシャードの先（build_order 順）でビルドされ、
    /build/repo の auto-aur-local リポジトリに入るので、依存側の makepkg -s が
    新しい版を見る。現行の逐次ビルドと同じ挙動がシャード内で成立する。

シャードへの割当は LPT（重い成分から順に、現在の負荷が最小のシャードへ）。
重みは --times（{pkgbase: 秒} の JSON）があれば実測値、無ければ 1 件 = 1。
現状の workflow は実測値を記録していないので --times を渡さず、全件 1 の均等重量。

出力（JSON）:
  {
    "shards": [{"shard": 0, "packages": [pkgbase, ...], "weight": 3.0}, ...],
    "matrix": {"shard": [0, 1, ...]}      # GitHub Actions の strategy.matrix 用
  }
ビルド対象が空のときは shards = [] / matrix は ["shard": [0]]（空 matrix を避けるため
ダミーを 1 つ返す。ジョブ側は has_work で skip する）。
"""
import argparse
import json
import sys
from collections import defaultdict


def die(msg):
    print(f"Error: {msg}", file=sys.stderr)
    sys.exit(1)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("lock", help="repo-data/lock.json")
    ap.add_argument("build_list", help="final_build_list.txt (pkgname を 1 行ずつ)")
    ap.add_argument("output", help="出力する shards.json")
    ap.add_argument("--shards", type=int, default=None,
                    help="シャード数（省略時は min(#成分, 4)）")
    ap.add_argument("--times", default=None,
                    help="任意: {pkgbase: 秒} の JSON を重みに使う")
    args = ap.parse_args()

    with open(args.lock) as f:
        lock = json.load(f)

    with open(args.build_list) as f:
        build_list = [line.strip() for line in f
                      if line.strip() and not line.startswith("#")]

    times = {}
    if args.times:
        with open(args.times) as f:
            times = json.load(f)

    infos = {pkg["name"]: pkg for pkg in lock.get("packages", [])}
    unknown = [p for p in build_list if p not in infos]
    if unknown:
        die(f"build list contains packages not in lock.json: {sorted(unknown)}")

    build_names = set(build_list)

    # pkgname -> pkgbase（ビルド単位）
    pkgbase_of = {n: infos[n].get("pkgbase", n) for n in build_names}
    units = sorted(set(pkgbase_of.values()))

    order_of = {n: infos[n].get("build_order", 0) for n in build_names}
    unit_order = {u: min(order_of[n] for n in build_names if pkgbase_of[n] == u)
                  for u in units}

    # 弱連結成分（union-find）。lock 内で依存し合う pkgbase は必ず同じシャードに入れる。
    parent = {u: u for u in units}

    def find(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    def union(a, b):
        ra, rb = find(a), find(b)
        if ra != rb:
            parent[max(ra, rb)] = min(ra, rb)

    for n in sorted(build_names):
        for dep in infos[n].get("deps") or []:
            if dep not in build_names:
                continue  # 今回はビルドしない依存は順序付け不要
            a, b = pkgbase_of[n], pkgbase_of[dep]
            if a != b:
                union(a, b)

    components = defaultdict(list)
    for u in units:
        components[find(u)].append(u)

    comp_list = []
    for members in components.values():
        members.sort(key=lambda u: (unit_order[u], u))
        weight = sum(float(times.get(u, 1)) for u in members)
        comp_list.append((weight, members))

    # LPT: 重い成分から。同点は名前順で決定的にする
    comp_list.sort(key=lambda c: (-c[0], c[1][0]))

    max_shards = max(1, len(comp_list))
    if args.shards is None:
        n = min(max_shards, 4)
    else:
        n = min(max(1, args.shards), max_shards)

    shards = [[] for _ in range(n)]
    loads = [0.0] * n
    for weight, members in comp_list:
        i = min(range(n), key=lambda k: (loads[k], k))
        loads[i] += weight
        shards[i].extend(members)

    out_shards = []
    for packages, load in zip(shards, loads):
        if not packages:
            continue
        out_shards.append({
            "shard": len(out_shards),
            "packages": sorted(packages, key=lambda u: (unit_order[u], u)),
            "weight": round(load, 3),
        })

    if out_shards:
        matrix = {"shard": [s["shard"] for s in out_shards]}
    else:
        # 空 matrix は GitHub Actions が展開に失敗しうるのでダミーを 1 つ
        matrix = {"shard": [0]}

    out = {"shards": out_shards, "matrix": matrix}
    with open(args.output, "w") as f:
        json.dump(out, f, indent=2)

    for s in out_shards:
        print(f"shard {s['shard']} (weight {s['weight']}): "
              f"{' '.join(s['packages'])}", file=sys.stderr)
    if not out_shards:
        print("no packages to build", file=sys.stderr)


if __name__ == "__main__":
    main()
