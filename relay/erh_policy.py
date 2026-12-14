"""Proposed Smart-ER eligibility gate, NOT an official funding authorization.

All facts in DEMO_PROFILE are fictional fixtures. No provider/payment call is made.
Keep policy switches here so PointA feedback does not require a Flutter change.
"""
from dataclasses import dataclass

POLICY_VERSION = 'demo-erh-v2'
POLICY_SOURCE = 'https://www.smartcommute.ca/public/publicpage.aspx?itemname=erh'

@dataclass(frozen=True)
class Policy:
    # Pending PointA clarification: a qualifying cancellation followed by a
    # planned/missed train connection is not automatically funded by default.
    allow_qualifying_transit_connection: bool = False
    # Only true for the fictional demo, where driver declarations are evidence.
    accept_demo_driver_declaration: bool = True

POLICY = Policy()

# Server-side fictional membership and journey context; never supplied by rider.
DEMO_PROFILE = {'registered': True, 'participating_workplace': True,
                'sustainable_travel_today': True, 'direction': 'homebound'}
QUALIFYING_DRIVER_REASONS = frozenset({'illness', 'family_emergency', 'unexpected_overtime'})
DRIVER_REASONS = QUALIFYING_DRIVER_REASONS | {'vehicle_breakdown', 'known_absence', 'voluntary_cancellation', 'other', 'unknown'}
REASONS = frozenset({'personal_emergency', 'family_emergency', 'unexpected_overtime',
    'carpool_partner_unavailable', 'bicycle_incident', 'missed_pickup',
    'missed_transit_only', 'known_absence', 'voluntary_cancellation', 'other'})
CONNECTIONS = frozenset({'none', 'planned', 'missed'})


def assess(*, reason, connection, profile, rider, driver_reason=None,
           grace_remaining=None, policy=None):
    """Return a preliminary decision. Actual destination/fare/dispatch is later."""
    policy = POLICY if policy is None else policy
    def result(level, message):
        return {'level': level, 'message': message, 'policyVersion': POLICY_VERSION,
                'simulationOnly': True, 'dispatchAuthorized': False}
    review = lambda message: result(2, message)
    deny = lambda message: result(3, message)
    # Level 3 covers explicit exclusions. Uncertain evidence falls back to
    # Level 2 (self-pay and existing reimbursement review), not automatic funding.
    if not profile['registered'] or not profile['participating_workplace']:
        return deny('This commuter is not registered with a participating workplace.')
    if not profile['sustainable_travel_today']:
        return deny('The sustainable transportation requirement has not been met.')
    if rider['status'] == 'cancelled':
        return deny('A voluntary rider cancellation is not eligible for automated ERH funding.')
    if reason in ('missed_transit_only', 'known_absence', 'voluntary_cancellation'):
        return deny('This reason alone is excluded from emergency ride funding.')
    if profile['direction'] == 'workbound' and reason != 'bicycle_incident':
        return deny('Ordinary travel to work is outside the current ERH policy.')
    if profile['direction'] not in ('homebound', 'workbound'):
        return review('The direction of the commute needs verification.')
    if reason == 'carpool_partner_unavailable':
        if driver_reason in ('known_absence', 'voluntary_cancellation'):
            return deny('A known absence or voluntary driver cancellation does not qualify under this demo policy.')
        # Whole-commute cancellations are explicit: no grace period is needed.
        # A scheduled roster alone is not evidence of participation.
        participation = rider['riderConfirmed'] or rider['pickedAt'] is not None
        disrupted = rider['status'] == 'driver_cancelled' or (rider['status'] == 'missed' and grace_remaining == 0)
        if not disrupted or not participation:
            return review('The affected pickup, rider participation or waiting period needs verification.')
        if driver_reason not in QUALIFYING_DRIVER_REASONS or not policy.accept_demo_driver_declaration:
            return review('The reason for the driver absence requires verification.')
        if connection != 'none' and not policy.allow_qualifying_transit_connection:
            return review('Funding for this transit-connection scenario is pending policy clarification.')
        return result(1, 'The recorded demo driver emergency meets the preliminary eligibility rules. Destination, fare and final authorization still need to be checked.')
    if reason == 'other':
        return review('An assessor must review the circumstances you describe.')
    if reason == 'missed_pickup':
        return review('A missed pickup alone does not establish a qualifying emergency.')
    return review('This reason may qualify, but independent supporting evidence is needed.')
