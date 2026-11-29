"""Seeded graph: groups of five, innocent households, shared NAT and devices."""
import random

def accounts(count=40000, rings=150, seed=2026):
    if rings < 1 or count < rings * 5 + 20:
        raise ValueError('need five accounts per ring plus at least 20 controls')
    rng = random.Random(seed)
    result = []
    for i in range(count):
        group = i // 5 if i < rings * 5 else -1
        device = f'ring-device-{group}' if group >= 0 else f'device-{i}'
        ip = f'ring-ip-{group}' if group >= 0 else f'nat-{i // 100}'
        # Benign households: exactly two accounts sharing both identifiers.
        if rings * 5 <= i < rings * 5 + 10:
            device, ip = f'household-{i // 2}', f'household-ip-{i // 2}'
        # Same device but distinct IPs: not a positive under our rule.
        if rings * 5 + 10 <= i < rings * 5 + 15:
            device, ip = 'public-terminal', f'terminal-ip-{i}'
        result.append(dict(id=i, device=device, ip=ip, truth=group, country=rng.choice(['RU','KZ','BY']),
                           target=(i // 5 * 5 + (i + 1) % 5) if group >= 0 else rng.randrange(count),
                           amount=rng.randrange(100,100000), day=rng.randrange(30)))
    return result
