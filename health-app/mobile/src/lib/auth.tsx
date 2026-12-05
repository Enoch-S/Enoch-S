import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from "react";
import { api, ApiError, loadApiUrl, setToken, setUnauthorizedHandler, type User } from "./api";
import { getItem, removeItem, setItem } from "./storage";

const TOKEN_KEY = "token";

interface Auth {
  /** False until the stored session has been checked on launch. */
  ready: boolean;
  user: User | null;
  signIn: (session: { token: string; user: User }) => Promise<void>;
  signOut: () => Promise<void>;
  setUser: (user: User) => void;
}

const AuthContext = createContext<Auth | null>(null);

export function AuthProvider({ children }: { children: ReactNode }) {
  const [ready, setReady] = useState(false);
  const [user, setUser] = useState<User | null>(null);

  const signOut = useCallback(async () => {
    setToken(null);
    setUser(null);
    await removeItem(TOKEN_KEY);
  }, []);

  useEffect(() => {
    setUnauthorizedHandler(() => void signOut());
    void (async () => {
      await loadApiUrl();
      const stored = await getItem(TOKEN_KEY);
      if (stored) {
        setToken(stored);
        try {
          setUser((await api.me()).user);
        } catch (err) {
          // Keep the token when the phone is simply offline; drop it only if the server rejected it.
          if (err instanceof ApiError && err.status === 401) await signOut();
        }
      }
      setReady(true);
    })();
    return () => setUnauthorizedHandler(null);
  }, [signOut]);

  const signIn = useCallback(async (session: { token: string; user: User }) => {
    setToken(session.token);
    await setItem(TOKEN_KEY, session.token);
    setUser(session.user);
  }, []);

  const value = useMemo(() => ({ ready, user, signIn, signOut, setUser }), [ready, user, signIn, signOut]);
  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
}

export function useAuth(): Auth {
  const ctx = useContext(AuthContext);
  if (!ctx) throw new Error("useAuth must be used inside AuthProvider");
  return ctx;
}
