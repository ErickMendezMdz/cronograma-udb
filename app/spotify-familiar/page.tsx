import { ModuleShell } from "@/components/layout/ModuleShell";
import { SpotifyFamilyAccess } from "@/features/spotify-familiar/components/SpotifyFamilyAccess";

export default function SpotifyFamiliarPage() {
  return (
    <ModuleShell title="Spotify Familiar">
      <SpotifyFamilyAccess />
    </ModuleShell>
  );
}
