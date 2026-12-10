export function AppBrand() {
  return (
    <div className="flex items-center gap-2 px-2 py-1.5">
      <span
        aria-hidden="true"
        className="grid size-7 place-items-center rounded-md bg-primary text-xs font-bold text-primary-foreground"
      >
        L
      </span>
      <span className="text-base font-semibold group-data-[collapsible=icon]:hidden">Luna</span>
    </div>
  )
}
