export function formatPrice(cents) {
  return `$${(cents / 100).toFixed(2)}`;
}

export function cartTotal(items) {
  return items.reduce((sum, item) => sum + item.priceCents * item.qty, 0);
}

export function describeCart(items) {
  const n = items.length;
  if (n === 0) return "Cart is empty";
  return n === 1 ? "1 item" : `${n} items`;
}
