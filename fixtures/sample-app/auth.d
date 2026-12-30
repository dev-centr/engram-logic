module sample.auth;

import sample.session;
import sample.audit;

interface IAuthGuard
{
    bool allow(string userId);
}

class BaseGuard : IAuthGuard
{
    bool strictMode;
    bool allow(string userId)
    {
        return userId.length > 0;
    }
}

class SessionGuard : BaseGuard
{
    uint activeChecks;

    override bool allow(string userId)
    {
        activeChecks++;
        if (!validateSession(userId))
        {
            logDenied(userId);
            return false;
        }
        return true;
    }
}
