import argparse
import sys
from bisect import bisect_left
from contextlib import nullcontext
from pathlib import Path
from typing import Optional


def read_list(path: Path, encoding: str) -> list[str]:
    with path.open(encoding=encoding, newline=None) as file:
        contents = file.read()
    if not contents:
        return []
    if contents.endswith("\n"):
        contents = contents[:-1]
    return contents.split("\n")


def validate_lists(source: list[str], reference: list[str]) -> None:
    for name, items in (
        ("Исходный файл", source),
        ("Эталонный файл", reference),
    ):
        seen = set()
        for item in items:
            if item in seen:
                raise ValueError(f"{name} содержит повторяющийся элемент: {item!r}.")
            seen.add(item)
    source_items = set(source)
    reference_items = set(reference)
    if source_items != reference_items:
        missing = sorted(reference_items - source_items)
        extra = sorted(source_items - reference_items)
        details = []
        if missing:
            details.append(f"Отсутствуют в исходном файле ({len(missing)}): {missing[:5]!r}")
        if extra:
            details.append(f"Лишние в исходном файле ({len(extra)}): {extra[:5]!r}")
        raise ValueError("Списки содержат разные элементы.\n" + "\n".join(details))


def longest_increasing_subsequence(ranks: list[int]) -> set[int]:
    tails: list[int] = []
    tail_indices: list[int] = []
    predecessors = [-1] * len(ranks)
    for index, rank in enumerate(ranks):
        position = bisect_left(tails, rank)
        if position:
            predecessors[index] = tail_indices[position - 1]
        if position == len(tails):
            tails.append(rank)
            tail_indices.append(index)
        else:
            tails[position] = rank
            tail_indices[position] = index
    anchors: set[int] = set()
    index = tail_indices[-1] if tail_indices else -1
    while index != -1:
        anchors.add(ranks[index])
        index = predecessors[index]
    return anchors


def count_inversions(ranks: list[int]) -> int:
    tree = [0] * (len(ranks) + 1)
    inversions = 0
    for rank in reversed(ranks):
        index = rank
        while index:
            inversions += tree[index]
            index -= index & -index
        index = rank + 1
        while index < len(tree):
            tree[index] += 1
            index += index & -index
    return inversions


def plan_sort(ranks: list[int]) -> tuple[list[tuple[int, int]], int, int]:
    anchors = longest_increasing_subsequence(ranks)
    left_candidates: list[int] = []
    right_candidates: list[int] = []
    previous_anchor = -1
    for rank in ranks:
        if rank in anchors:
            previous_anchor = rank
        elif rank < previous_anchor:
            left_candidates.append(rank)
        else:
            right_candidates.append(rank)
    left_candidates.sort()
    right_candidates.sort(reverse=True)
    order = ranks.copy()
    moves: list[tuple[int, int]] = []
    for candidates, direction in ((left_candidates, -1), (right_candidates, 1)):
        for rank in candidates:
            start = order.index(rank)
            end = start
            if direction == -1:
                while end > 0 and order[end - 1] > rank:
                    end -= 1
            else:
                while end < len(order) - 1 and order[end + 1] < rank:
                    end += 1
            if start == end:
                raise RuntimeError("Не удалось построить оптимальный план.")
            order.insert(end, order.pop(start))
            moves.append((start, end))
    min_moves = len(ranks) - len(anchors)
    min_crossings = count_inversions(ranks)
    planned_crossings = sum(abs(end - start) for start, end in moves)
    if (
        order != list(range(len(ranks)))
        or len(moves) != min_moves
        or planned_crossings != min_crossings
    ):
        raise RuntimeError("Построенный план не прошёл проверку оптимальности.")
    return moves, min_moves, min_crossings


def shorten_element(item: str) -> str:
    if len(item) > 30:
        return f"{item[:16]} ... {item[-9:]}"
    return item


def show_sort(
    source: list[str],
    reference: list[str],
    moves_only: bool = False,
    output: Optional[Path] = None,
    short: bool = False,
) -> None:
    validate_lists(source, reference)
    reference_ranks = {item: rank for rank, item in enumerate(reference)}
    ranks = [reference_ranks[item] for item in source]
    moves, min_moves, min_crossings = plan_sort(ranks)
    current = source.copy()
    total_crossings = 0
    destination = nullcontext(sys.stdout) if output is None else output.open("w", encoding="utf-8")
    step_width = len(str(len(moves)))
    with destination as stream:
        if not short:
            print(f"Количество элементов: {len(source)}", file=stream)
            if not moves_only:
                print(f"Исходный список: {current}", file=stream)
            print(f"Минимум перемещений: {min_moves}", file=stream)
            print(f"Минимум перепрыгиваний: {min_crossings}", file=stream)
        for step, (start, end) in enumerate(moves, start=1):
            item = current[start]
            if short:
                arrow = "↑" if end < start else "↓"
                if end == len(current) - 1:
                    anchor_index = end
                    target = f"{shorten_element(current[anchor_index])}•"
                else:
                    anchor_index = end if end < start else end + 1
                    target = f"•{shorten_element(current[anchor_index])}"
                print(
                    f"{step:0{step_width}d}) [{start + 1}] {shorten_element(item)} "
                    f"{arrow} [{anchor_index + 1}] {target}",
                    file=stream,
                )
            current.insert(end, current.pop(start))
            crossings = abs(end - start)
            total_crossings += crossings
            if short:
                continue
            print(
                f"\nШаг {step}. Перемещение элемента {item!r} "
                f"с позиции {start + 1} на позицию {end + 1}.",
                file=stream,
            )
            if end < len(current) - 1:
                print(
                    f"Куда вставить: перед элементом {current[end + 1]!r}.",
                    file=stream,
                )
            else:
                print(
                    f"Куда вставить: после элемента {current[end - 1]!r} "
                    "(в конец списка).",
                    file=stream,
                )
            print(f"Перепрыгиваний: {crossings}", file=stream)
            if not moves_only:
                print(f"Результат: {current}", file=stream)
        if current != reference:
            raise RuntimeError("Результат не совпадает с эталоном.")
        if not short:
            print("\nСортировка завершена.", file=stream)
            print(f"Всего перемещений: {len(moves)}", file=stream)
            print(f"Всего перепрыгиваний: {total_crossings}", file=stream)
            print("Совпадение с эталонным списком: да", file=stream)


def main() -> int:
    parser = argparse.ArgumentParser(description="Пошаговая сортировка списка по эталонному файлу.")
    parser.add_argument("source", type=Path, help="Путь к исходному списку.")
    parser.add_argument("reference", type=Path, help="Путь к эталонному списку.")
    parser.add_argument(
        "output",
        type=Path,
        nargs="?",
        help="Путь к файлу отчёта. Если не указан, вывод идёт в терминал.",
    )
    parser.add_argument(
        "--encoding",
        default="utf-8-sig",
        help="Кодировка файлов (по умолчанию UTF-8, с поддержкой BOM).",
    )
    parser.add_argument(
        "--moves-only",
        action="store_true",
        help="Не выводить весь список после каждого перемещения.",
    )
    parser.add_argument(
        "--short",
        action="store_true",
        help="Выводить только короткие инструкции о перемещениях.",
    )
    args = parser.parse_args()
    try:
        source = read_list(args.source, args.encoding)
        reference = read_list(args.reference, args.encoding)
        if args.output is not None and args.output.exists():
            protected_paths = (args.source, args.reference, Path(__file__))
            if any(args.output.samefile(path) for path in protected_paths):
                raise ValueError("Файл отчёта не должен совпадать с входными файлами или программой.")
        show_sort(source, reference, args.moves_only, args.output, args.short)
    except (OSError, ValueError, LookupError) as error:
        print(f"Ошибка: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
