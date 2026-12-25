cd ci; python3 -u stats.py > /tmp/s.txt 2>&1 & python3 -u ci/describe.py ci/list3.txt; wait; cat /tmp/s.txt
