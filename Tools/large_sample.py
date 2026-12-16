"""Write a synthetic wide tab-delimited file for large-grid benchmarks."""
import argparse

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("path")
parser.add_argument("count", type=int, nargs="?", default=3_900_000)
parser.add_argument("--sparse", action="store_true", help="use a separate two-column file with a wide numeric range")
args = parser.parse_args()
count = args.count
if args.sparse:
    with open(args.path, "x", encoding="utf-8", newline="", buffering=4 << 20) as output:
        output.write("Row ID\tQuantity\n")
        for row in range(count):
            output.write(f"{row}\t{(row * 15485863 + 193) % count}\n")
    raise SystemExit

columns = ["Record ID", "Region", "Count"] + [f"Field {n}" for n in range(1, 30)] + ["Batch", "Status"]
suffixes = ["\t" + "\t".join([f"X{i:03d}{n:02d}" for n in range(1,30)]) +
            f"\tB{i:03d}\t" + ("Open" if i % 2 else "Closed") + "\r\n" for i in range(100)]
with open(args.path, "x", encoding="utf-8", newline="", buffering=4 << 20) as output:
    output.write("\t".join(columns) + "\r\n")
    for row in range(count):
        shuffled = (row * 15485863 + 193) % count
        output.write(f"{shuffled:09d}\tR{row % 64:02d}\t{(shuffled * 11) % 100000}{suffixes[row % 100]}")
