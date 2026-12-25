pip install -q shapely; cd ci; python3 -u measure.py AZ MO > /tmp/a & python3 -u measure.py UT CT > /tmp/b; wait; cat /tmp/a /tmp/b
