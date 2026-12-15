import time
import logging

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(message)s"
)

def count_sum(target: int = 1000, delay: float = 1.0) -> int:
    total = 0
    for i in range(1, target + 1):
        total += i
        logging.info(f"Step {i}/{target} | Current sum: {total}")
        if delay > 0:
            time.sleep(delay)
    return total

if __name__ == "__main__":
    logging.info("Starting counter container...")
    result = count_sum(target=1000, delay=1.0)
    logging.info(f"Finished! Final sum: {result}")