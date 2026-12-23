import { ModuleShell } from "@/components/layout/ModuleShell";
import { PrettySalonAccess } from "@/features/pretty-salon/components/PrettySalonAccess";

export default function PrettyEscritorioPage() {
  return (
    <ModuleShell title="Pretty Salon" chrome={false} className="bg-[#101113] p-0" contentClassName="mt-0">
      <PrettySalonAccess />
    </ModuleShell>
  );
}
