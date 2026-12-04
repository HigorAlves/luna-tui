export function formatPrice(cents) {
  return `$${(cents / 100).toFixed(2)}`;
}

export function cartTotal(items) {
  return items.reduce((sum, item) => sum + item.priceCents * item.qty, 0);
}

export function describeCart(items) {
  const count = items.length;
  if (count === 0) return "Cart is empty";
  return count === 1 ? "1 item" : `${count} items`;
}
