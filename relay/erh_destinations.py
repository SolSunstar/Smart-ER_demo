"""Offline demo destination catalogue. No geocoding, timetable or fare lookup."""
STATIONS = {
    'downsview_park': ('Downsview Park GO', '80 Carl Hall Rd, North York, ON',
                       'https://www.gotransit.com/en/find-a-station/dw/station-details'),
    'rutherford': ('Rutherford GO', '699 Westburne Drive, Vaughan, ON',
                   'https://www.gotransit.com/en/find-a-station-or-stop/00028/station-details'),
    'maple': ('Maple GO', '30 Station Street, Vaughan, ON',
              'https://www.gotransit.com/en/find-a-station/mp/station-details'),
}
SCHEDULED = {'R-001': 'North York Civic Centre', 'R-002': 'Yorkdale Shopping Centre'}


def catalogue(participant):
    return [
        {'id': 'scheduled', 'name': SCHEDULED[participant], 'kind': 'scheduled',
         'detail': 'Original scheduled destination (demo itinerary)'},
        {'id': 'home', 'name': 'Home', 'kind': 'home',
         'detail': 'Use your registered Home Token; address changes require staff review.'},
        *[{'id': key, 'name': name, 'kind': 'station', 'detail': address, 'source': source}
          for key, (name, address, source) in STATIONS.items()],
        {'id': 'other_destination', 'name': 'Other destination', 'kind': 'other',
         'detail': 'Enter a destination for manual review.'},
    ]


# Resolve the stable ID against the server catalogue. An arbitrary address
# is accepted only as a manual-review request, never as a verified location.
def verify(participant, data):
    key = data.get('destinationId')
    address = data.get('destinationText', '')
    if not isinstance(key, str) or not isinstance(address, str) or len(address) > 200:
        return None
    item = next((entry for entry in catalogue(participant) if entry['id'] == key), None)
    if item is None:
        return None
    if item['kind'] == 'other':
        if not address.strip():
            return None
    elif address.strip():
        # Never accept a replacement address for a catalogue entry.
        return None
    if key != 'home' and 'homeToken' in data:
        return None
    return item
