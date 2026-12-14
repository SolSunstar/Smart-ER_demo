"""Fictional CAD fare and simulated transport only. No provider integration."""
CAP_CENTS = 7500
FARES = {
    'R-001': {'scheduled': 2850, 'home': 3275, 'downsview_park': 1825,
              'rutherford': 2450, 'maple': 2900},
    'R-002': {'scheduled': 2450, 'home': 3690, 'downsview_park': 1690,
              'rutherford': 2575, 'maple': 3100},
}


# Integer cents avoid floating-point currency errors. Unknown destinations
# have no automatic quote; the fare cap is a configurable demo policy.
def quote(participant, destination_id):
    cents = FARES.get(participant, {}).get(destination_id)
    if cents is None:
        return None
    return {'fareCents': cents, 'capCents': CAP_CENTS, 'currency': 'CAD',
            'withinCap': cents <= CAP_CENTS, 'simulationOnly': True}


# Accelerated 45-second timeline derived from a monotonic clock. This is
# a fictional booking status, not Uber or a GPS tracking integration.
def tracking(booking, now):
    elapsed = max(0, int(now - booking['started']))
    if elapsed < 5:
        state, eta = 'requested', 5 - elapsed
    elif elapsed < 15:
        state, eta = 'assigned', 15 - elapsed
    elif elapsed < 25:
        state, eta = 'arrived', 25 - elapsed
    elif elapsed < 45:
        state, eta = 'in_transit', 45 - elapsed
    else:
        state, eta = 'completed', 0
    return {k: v for k, v in booking.items() if k != 'started'} | {
        'state': state, 'nextUpdateSeconds': eta, 'simulationOnly': True}
