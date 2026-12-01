import { HomeRegular, ListRegular, MusicNote2Regular, PersonRegular, SearchRegular, SettingsRegular } from '@fluentui/react-icons';
import { NavLink, useNavigate } from 'react-router-dom';
import { useSessionStore } from '../stores/session';

const NAV_ITEMS = [
  { to: '/discover', label: '推荐', icon: <HomeRegular /> },
  { to: '/search', label: '搜索', icon: <SearchRegular /> },
  { to: '/library', label: '列表', icon: <ListRegular /> },
  { to: '/profile', label: '我的', icon: <PersonRegular /> },
];

const STATUS_TEXT: Record<string, string> = {
  online: '已连接',
  offline: '连接失败',
  checking: '连接中…',
  unknown: '未配置',
};

export default function Sidebar() {
  const navigate = useNavigate();
  const status = useSessionStore((state) => state.serverStatus);
  const baseUrl = useSessionStore((state) => state.baseUrl);

  return (
    <aside className="sidebar">
      <div className="sidebar__brand">
        <div className="brand-mark">
          <MusicNote2Regular />
        </div>
        <div className="brand-text">
          <strong>Tonicuisc</strong>
          <span>Windows 客户端</span>
        </div>
      </div>

      <nav className="nav">
        {NAV_ITEMS.map((item) => (
          <NavLink
            key={item.to}
            to={item.to}
            className={({ isActive }) => `nav-item ${isActive ? 'active' : ''}`}
          >
            <span className="nav-item__icon">{item.icon}</span>
            <span className="nav-item__label">{item.label}</span>
          </NavLink>
        ))}
      </nav>

      <div className="sidebar__spacer" />

      <div className="sidebar__foot">
        <div className="server-state" title={baseUrl || '还没有配置服务器'}>
          <span className={`status-dot ${status}`} />
          <span className="server-address">{STATUS_TEXT[status] ?? '未连接'}</span>
          <span className="server-address muted" style={{ marginLeft: 'auto', maxWidth: 96 }}>
            {baseUrl.replace(/^https?:\/\//, '') || '未设置'}
          </span>
        </div>
        <button className="nav-item" onClick={() => navigate('/settings')} style={{ width: '100%' }}>
          <span className="nav-item__icon">
            <SettingsRegular />
          </span>
          <span className="nav-item__label">设置</span>
        </button>
      </div>
    </aside>
  );
}
