import { LunaMark } from "@hardness/ui/components/luna-mark"

export function AppBrand() {
  return (
    <div className="flex items-center gap-2.5 px-1 py-1.5">
      <LunaMark size={28} className="shrink-0 rounded-md" />
      <span className="text-base font-semibold tracking-tight group-data-[collapsible=icon]:hidden">Luna</span>
    </div>
  )
}
