import { Plus } from 'lucide-react';
import { useState } from 'react';
import type { Address } from 'viem';
import type { SessionView } from '@/hooks/useVaultState';
import { CreateAgentForm } from './CreateAgentForm';
import { SessionCard } from './SessionCard';
import { Button, SectionTitle } from './ui';

interface Props {
  owner: Address;
  sessions: SessionView[];
  registrySet: boolean;
  scanning: boolean;
  onChanged: () => void;
}

export function AgentsPanel({ owner, sessions, registrySet, scanning, onChanged }: Props) {
  const [creating, setCreating] = useState(false);
  return (
    <section className="card p-6" aria-label="Agents">
      <SectionTitle
        action={
          !creating && (
            <Button onClick={() => setCreating(true)}>
              <Plus className="h-4 w-4" aria-hidden /> New agent key
            </Button>
          )
        }
      >
        Agents
      </SectionTitle>
      {creating && (
        <div className="mb-4">
          <CreateAgentForm owner={owner} registrySet={registrySet} onCreated={onChanged} onClose={() => setCreating(false)} />
        </div>
      )}
      {sessions.length === 0 ? (
        <p className="text-sm text-muted">
          {scanning ? 'Looking for your agent keys onchain…' : 'No agent keys yet. Create one to give an AI agent a capped spending budget.'}
        </p>
      ) : (
        <div className="grid gap-3 lg:grid-cols-2">
          {sessions.map((s) => (
            <SessionCard key={s.key} owner={owner} session={s} onChanged={onChanged} />
          ))}
        </div>
      )}
    </section>
  );
}
