export function formatQty(n) {
  if (n === 0) return "no items";
  return n === 1 ? "1 item" : `${n} items`;
}
