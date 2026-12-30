#!/usr/bin/env python3
"""Parallel Sep-CMA-ES / adaptive (mu, lambda)-ES optimizer for Xixi-AIAutoMove config.gd.

Optimizes ARB_* parameters STRICTLY on TRAIN_SEEDS (1000..1023).
Never touches VAL_SEEDS (2000..2023) during search!
"""
import argparse
import json
import math
import multiprocessing as mp
import pathlib
import re
import time

import numpy as np

import sim_arena_bench as bench

CONFIG_PATH = bench.ROOT / "bot/config.gd"

# (name, lo, hi, init_sigma_frac)
PARAM_SPACE = [
    ("ARB_HORIZON", 0.56, 0.90, 0.14),
    ("ARB_STAGE1_T", 0.16, 0.30, 0.14),
    ("ARB_TIME_URGENCY", 1.8, 5.2, 0.16),
    ("ARB_HIT_MARGIN", 1.45, 2.15, 0.14),
    ("ARB_HARD_PAD", 3.5, 11.0, 0.16),
    ("ARB_GRAZE_WEIGHT", 0.12, 0.55, 0.16),
    ("ARB_LETHALITY", 2.5, 8.0, 0.16),
    ("ARB_W_PROJ", 1.0, 2.8, 0.16),
    ("ARB_W_CONTACT", 0.9, 2.6, 0.16),
    ("ARB_W_ROOM", 4.0, 14.0, 0.16),
    ("ARB_W_ENCLOSE", 3.5, 13.0, 0.16),
    ("ARB_W_CROWD_OCT", 0.3, 3.8, 0.18),
    ("ARB_W_WALL", 14.0, 52.0, 0.18),
    ("ARB_WALL_CAP", 160.0, 310.0, 0.14),
    ("ARB_W_CORNER", 12.0, 65.0, 0.18),
    ("ARB_W_CENTER", 1.0, 10.0, 0.18),
    ("ARB_WALL_ROOM_SCALE", 0.45, 1.35, 0.16),
    ("ARB_W_DPS", 4.0, 12.0, 0.14),
    ("ARB_W_HYST", 0.15, 1.25, 0.16),
    ("ARB_W_REVERSE", 0.20, 1.60, 0.16),
    ("ARB_HOMING_BEND", 0.18, 0.78, 0.16),
    ("ARB_MICRO_SPEED", 0.35, 0.65, 0.14),
    ("ARB_TREE_REWARD", 9.0, 18.0, 0.14),
    ("ARB_TREE_TRADE_MULT", 0.50, 0.98, 0.14),
    ("ARB_TREE_DROP_LINGER_REWARD", 10.0, 20.0, 0.14),
    ("ARB_FRUIT_REWARD", 11.0, 22.0, 0.14),
    ("ARB_EVO_REWARD", 16.0, 28.0, 0.14),
]


def _eval_candidate(args):
    cfg, archs, seeds, duration = args
    tot_hits = 0.0
    deaths = 0
    wrg = 0
    ts = tf = fs = fe = es = ee = 0
    arch_hits = {}
    for a in archs:
        ah = 0
        for s in seeds:
            r = bench.run_wave(a, s, bench.SimArbiterV04, cfg, duration, False)
            ah += r["hits_total"]
            tot_hits += r["hits_total"]
            if not r["survived"]:
                deaths += 1
            wrg += r["wrong_evo_count"]
            ts += r["trees_spawned"]
            tf += r["trees_felled"]
            fs += r["low_hp_fruits_spawned"]
            fe += r["low_hp_fruits_eaten"]
            es += r["evo_target_spawned"]
            ee += r["evo_target_eaten"]
        arch_hits[a] = ah / max(len(seeds), 1)
    n_waves = len(archs) * len(seeds)
    hits_pw = tot_hits / max(n_waves, 1)
    tree_rate = (tf / ts) if ts > 0 else 1.0
    fruit_rate = (fe / fs) if fs > 0 else 1.0
    evo_rate = (ee / es) if es > 0 else 1.0

    # Lower loss is better. Strongly penalize deaths, wrong evos, and missed objectives.
    loss = (
        hits_pw
        + deaths * 5.0
        + wrg * 18.0
        + max(0.0, 0.92 - tree_rate) * 28.0
        + max(0.0, 0.92 - fruit_rate) * 28.0
        + max(0.0, 0.92 - evo_rate) * 28.0
        # Balance worst archetype so we never regress one wave type to win another
        + max(arch_hits.values()) * 0.25
        + arch_hits.get("bullet_rain", 0.0) * 4.0
    )
    return loss, {
        "loss": loss,
        "hits_pw": hits_pw,
        "deaths": deaths,
        "wrg": wrg,
        "tree": tree_rate,
        "fruit": fruit_rate,
        "evo": evo_rate,
        "arch_hits": arch_hits,
    }


def write_config(cfg_updates):
    txt = CONFIG_PATH.read_text(encoding="utf-8")
    for k, v in cfg_updates.items():
        val_str = f"{round(float(v), 2):.2f}"
        # Strip redundant trailing zero only if >= 2 decimals? Keep clean 2-decimal floats.
        pat = rf"^(const\s+{re.escape(k)}\s*:=\s*)(-?\d+(?:\.\d+)?)"
        txt, n = re.subn(pat, rf"\g<1>{val_str}", txt, count=1, flags=re.M)
        if n != 1:
            raise RuntimeError(f"Failed to update {k} in config.gd")
    CONFIG_PATH.write_text(txt, encoding="utf-8")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gens", type=int, default=14)
    ap.add_argument("--pop", type=int, default=16)
    ap.add_argument("--seeds", type=int, default=10)
    ap.add_argument("--confirm-seeds", type=int, default=24)
    ap.add_argument("--duration", type=float, default=25.0)
    ap.add_argument("--workers", type=int, default=16)
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--apply", action="store_true")
    ap.add_argument("--save-json", default="")
    args = ap.parse_args()

    rng = np.random.default_rng(args.seed)
    base_cfg = bench.load_config()
    archs = list(bench.ARCHETYPES)
    train_seeds = bench.TRAIN_SEEDS[:args.seeds]
    confirm_seeds = bench.TRAIN_SEEDS[:args.confirm_seeds]

    dim = len(PARAM_SPACE)
    lo = np.array([p[1] for p in PARAM_SPACE], dtype=np.float64)
    hi = np.array([p[2] for p in PARAM_SPACE], dtype=np.float64)
    span = hi - lo
    x0 = np.array([(base_cfg[p[0]] - p[1]) / (p[2] - p[1]) for p in PARAM_SPACE], dtype=np.float64)
    x0 = np.clip(x0, 0.01, 0.99)
    sig0 = np.array([p[3] for p in PARAM_SPACE], dtype=np.float64)

    mean = x0.copy()
    sigma = sig0.copy()
    mu = max(4, args.pop // 3)
    weights = np.log(mu + 0.5) - np.log(np.arange(1, mu + 1))
    weights /= weights.sum()

    best_loss = math.inf
    best_vec = x0.copy()
    best_info = None
    history = []

    def vec_to_cfg(vec):
        c = dict(base_cfg)
        vals = lo + np.clip(vec, 0.0, 1.0) * span
        for i, (name, _, _, _) in enumerate(PARAM_SPACE):
            c[name] = round(float(vals[i]), 3)
        return c

    t_start = time.perf_counter()
    with mp.Pool(args.workers) as pool:
        # Evaluate current baseline on train_seeds
        base_loss, base_info = _eval_candidate((base_cfg, archs, train_seeds, args.duration))
        best_loss, best_info = base_loss, base_info
        print(f"[GEN 00] BASE loss={base_loss:.3f} hits={base_info['hits_pw']:.2f} deaths={base_info['deaths']} wrg={base_info['wrg']} tree={base_info['tree']*100:.1f}% fr={base_info['fruit']*100:.1f}% evo={base_info['evo']*100:.1f}% arch={ {k: round(v, 2) for k, v in base_info['arch_hits'].items()} }")

        for gen in range(1, args.gens + 1):
            # Antithetic sampling + elitist injection of best_vec
            cands = [best_vec.copy()]
            half = max(1, (args.pop - 1) // 2)
            for _ in range(half):
                z = rng.normal(0.0, 1.0, size=dim)
                cands.append(np.clip(mean + sigma * z, 0.0, 1.0))
                if len(cands) < args.pop:
                    cands.append(np.clip(mean - sigma * z, 0.0, 1.0))
            while len(cands) < args.pop:
                cands.append(np.clip(mean + sigma * rng.normal(0.0, 1.0, size=dim), 0.0, 1.0))

            tasks = [(vec_to_cfg(v), archs, train_seeds, args.duration) for v in cands]
            res = pool.map(_eval_candidate, tasks)
            order = np.argsort([r[0] for r in res])

            top_vecs = np.array([cands[i] for i in order[:mu]])
            new_mean = (weights[:, None] * top_vecs).sum(axis=0)
            # Sep-CMA-ES diagonal variance update with gentle damping
            var = (weights[:, None] * (top_vecs - mean[None, :]) ** 2).sum(axis=0)
            sigma = np.clip(0.65 * sigma + 0.35 * np.sqrt(var + 1e-6) * 1.15, 0.025, 0.30)
            mean = 0.25 * mean + 0.75 * new_mean

            gen_best_i = int(order[0])
            gen_loss, gen_info = res[gen_best_i]
            improved = ""
            if gen_loss < best_loss:
                best_loss = gen_loss
                best_vec = cands[gen_best_i].copy()
                best_info = gen_info
                improved = " *NEW BEST*"
            history.append({"gen": gen, "gen_best_loss": gen_loss, "best_loss": best_loss, "hits_pw": gen_info["hits_pw"], "deaths": gen_info["deaths"]})
            print(f"[GEN {gen:02d}] loss={gen_loss:.3f} hits={gen_info['hits_pw']:.2f} deaths={gen_info['deaths']} wrg={gen_info['wrg']} tree={gen_info['tree']*100:.1f}% fr={gen_info['fruit']*100:.1f}% evo={gen_info['evo']*100:.1f}% arch={ {k: round(v, 2) for k, v in gen_info['arch_hits'].items()} }{improved}", flush=True)

        # Confirm top candidate vs baseline on FULL 24 TRAIN seeds (never val!)
        best_cfg = vec_to_cfg(best_vec)
        conf_base_loss, conf_base = _eval_candidate((base_cfg, archs, confirm_seeds, args.duration))
        conf_best_loss, conf_best = _eval_candidate((best_cfg, archs, confirm_seeds, args.duration))
        print(f"\n[CONFIRM FULL TRAIN ({len(confirm_seeds)} seeds)]")
        print(f"  BASE: loss={conf_base_loss:.3f} hits={conf_base['hits_pw']:.2f} deaths={conf_base['deaths']} wrg={conf_base['wrg']} tree={conf_base['tree']*100:.1f}% fr={conf_base['fruit']*100:.1f}% evo={conf_base['evo']*100:.1f}% arch={ {k: round(v, 2) for k, v in conf_base['arch_hits'].items()} }")
        print(f"  BEST: loss={conf_best_loss:.3f} hits={conf_best['hits_pw']:.2f} deaths={conf_best['deaths']} wrg={conf_best['wrg']} tree={conf_best['tree']*100:.1f}% fr={conf_best['fruit']*100:.1f}% evo={conf_best['evo']*100:.1f}% arch={ {k: round(v, 2) for k, v in conf_best['arch_hits'].items()} }")

    wall = time.perf_counter() - t_start
    updates = {name: round(float(best_cfg[name]), 2) for name, _, _, _ in PARAM_SPACE}
    print(f"\nWall time: {wall:.1f}s")
    print("Best parameters:")
    for k, v in updates.items():
        if abs(v - float(base_cfg[k])) >= 0.01:
            print(f"  {k}: {base_cfg[k]} -> {v}")

    if args.apply and conf_best_loss < conf_base_loss:
        write_config(updates)
        print(f"\nApplied best parameters -> {CONFIG_PATH}")
    elif args.apply:
        print("\nSkipped apply: candidate did not beat baseline on full train confirm.")

    if args.save_json:
        out = pathlib.Path(args.save_json)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(json.dumps({
            "wall_s": wall,
            "confirm_base": conf_base,
            "confirm_best": conf_best,
            "updates": updates,
            "history": history,
        }, indent=2), encoding="utf-8")


if __name__ == "__main__":
    main()
