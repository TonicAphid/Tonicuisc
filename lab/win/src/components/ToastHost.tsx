import { CheckmarkCircleRegular, DismissRegular, InfoRegular, WarningRegular } from '@fluentui/react-icons';
import { useToastStore } from '../stores/toast';

const ICONS = {
  info: <InfoRegular />,
  success: <CheckmarkCircleRegular />,
  error: <WarningRegular />,
};

export default function ToastHost() {
  const items = useToastStore((state) => state.items);
  const dismiss = useToastStore((state) => state.dismiss);

  if (items.length === 0) return null;

  return (
    <div className="toast-host" role="status" aria-live="polite">
      {items.map((item) => (
        <div className={`toast ${item.tone}`} key={item.id}>
          <span style={{ display: 'inline-flex', fontSize: 16 }}>{ICONS[item.tone]}</span>
          <span className="toast__message">{item.message}</span>
          <button className="toast__close" onClick={() => dismiss(item.id)} aria-label="关闭提示">
            <DismissRegular />
          </button>
        </div>
      ))}
    </div>
  );
}
