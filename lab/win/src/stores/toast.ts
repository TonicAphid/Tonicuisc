import { create } from 'zustand';

export type ToastTone = 'info' | 'success' | 'error';

export interface ToastItem {
  id: number;
  message: string;
  tone: ToastTone;
}

interface ToastState {
  items: ToastItem[];
  push: (message: string, tone?: ToastTone) => void;
  dismiss: (id: number) => void;
}

let nextId = 1;

export const useToastStore = create<ToastState>((set, get) => ({
  items: [],
  push(message, tone = 'info') {
    const id = nextId++;
    set({ items: [...get().items, { id, message, tone }] });
    window.setTimeout(() => get().dismiss(id), 4200);
  },
  dismiss(id) {
    set({ items: get().items.filter((item) => item.id !== id) });
  },
}));

export function toast(message: string, tone: ToastTone = 'info'): void {
  useToastStore.getState().push(message, tone);
}
