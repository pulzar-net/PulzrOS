import { useState } from 'react';
import { SERVER_SAID, explain, type WifiFailureInfo } from '@pulzr/ui/wifi';
import Dialog from '@/components/ui/Dialog';
import Button from '@/components/ui/Button';
import Fact, { FactList } from '@/components/Fact';
import styles from './Wifi.module.css';

const SEEN_KEY = 'pulzr.wifi-failure-seen';

function readSeen() {
  try {
    return sessionStorage.getItem(SEEN_KEY);
  } catch {
    return null;
  }
}

/**
 * A new failure opens by itself, once; after that it is a click away. "Once"
 * survives a page reload, because the same failure popping up every time
 * somebody looks at the page is the page shouting.
 */
export function useFailurePopup(failure: WifiFailureInfo | null | undefined) {
  const [seen, setSeen] = useState(readSeen);
  const [reopened, setReopened] = useState(false);
  const open = !!failure && (failure.at !== seen || reopened);

  const close = () => {
    if (failure) {
      setSeen(failure.at);
      try {
        sessionStorage.setItem(SEEN_KEY, failure.at);
      } catch {
        // Private windows: it will be announced again next visit, which is fine.
      }
    }
    setReopened(false);
  };

  return { open, close, show: () => setReopened(true) };
}

export default function WifiFailure({
  failure,
  ssid,
  open,
  onClose,
}: {
  failure: WifiFailureInfo | null | undefined;
  ssid: string;
  open: boolean;
  onClose: () => void;
}) {
  if (!failure) return null;
  const { title, meaning, fix } = explain(failure, ssid);

  return (
    <Dialog
      open={open}
      onClose={onClose}
      size="compact"
      title={title}
      footer={
        <Button variant="primary" onClick={onClose}>
          OK
        </Button>
      }
    >
      <p className={styles.explain}>{meaning}</p>
      <p className={styles.explain}>{fix}</p>
      <FactList>
        <Fact label="Network" value={ssid} />
        {failure.detail &&
          SERVER_SAID.has(failure.code) &&
          failure.detail.toLowerCase() !== title.toLowerCase() && (
          <Fact label="Server said" value={failure.detail} mono />
        )}
        <Fact label="When" value={failure.at} />
      </FactList>
    </Dialog>
  );
}
