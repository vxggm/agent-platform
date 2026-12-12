/*
 * Cocoon GitHub Manager MCP (C11 / stdio JSON-RPC 2.0 / arm64)
 * 用 OS 自带 curl 调 GitHub REST API；GITHUB_TOKEN 由环境变量传入（AI 传参）。
 * 工具：whoami / list_repos / search_repos / get_repo / create_issue
 * 编译: gcc -O2 -std=c11 -static -o github-mcp github_mcp.c
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>

static void logmsg(const char *s) { fprintf(stderr, "[github-mcp] %s\n", s); }

static void json_str(const char *j, const char *key, char *out, size_t cap) {
    out[0]=0;
    char pat[128]; snprintf(pat,sizeof(pat),"\"%s\"",key);
    const char *p=strstr(j,pat); if(!p)return;
    p=strchr(p,':'); if(!p)return; p++;
    while(*p&&isspace((unsigned char)*p))p++;
    if(*p!='"')return; p++;
    size_t n=0;
    while(*p&&*p!='"'&&n+1<cap){ if(*p=='\\'&&*(p+1))p++; out[n++]=*p++; }
    out[n]=0;
}

static void send_raw(const char *s){ printf("%s\n",s); fflush(stdout); }

static char *curl_get(const char *url, const char *token) {
    char cmd[8192];
    if (token && token[0])
        snprintf(cmd,sizeof(cmd),"curl -sS -m 25 -H \"Authorization: Bearer %s\" -H \"Accept: application/vnd.github+json\" -H \"User-Agent: cocoon-ai\" \"%s\" 2>/dev/null",token,url);
    else
        snprintf(cmd,sizeof(cmd),"curl -sS -m 25 -H \"Accept: application/vnd.github+json\" -H \"User-Agent: cocoon-ai\" \"%s\" 2>/dev/null",url);
    FILE *fp=popen(cmd,"r"); if(!fp)return NULL;
    size_t cap=65536,n=0; char *buf=malloc(cap);
    if(!buf){pclose(fp);return NULL;}
    int c;
    while((c=fgetc(fp))!=EOF){ if(n+1>=cap){cap*=2;char*t=realloc(buf,cap);if(!t)break;buf=t;} buf[n++]=(char)c; }
    buf[n]=0; pclose(fp); return buf;
}

static void curl_post(const char *url, const char *token, const char *bodyjson, char *out, size_t outcap) {
    char cmd[16384];
    snprintf(cmd,sizeof(cmd),"curl -sS -m 25 -X POST -H \"Authorization: Bearer %s\" -H \"Accept: application/vnd.github+json\" -H \"User-Agent: cocoon-ai\" -H \"Content-Type: application/json\" -d '%s' \"%s\" 2>/dev/null",token,bodyjson,url);
    FILE *fp=popen(cmd,"r"); if(!fp){out[0]=0;return;}
    size_t n=0; int c;
    while((c=fgetc(fp))!=EOF&&n+1<outcap)out[n++]=(char)c;
    out[n]=0; pclose(fp);
}

static void reply_text(int id, const char *text) {
    char esc[32768]; size_t n=0;
    for(const char*p=text;*p&&n+2<sizeof(esc);p++){
        if(*p=='"'||*p=='\\')esc[n++]='\\';
        if(*p=='\n'){esc[n++]='\\';esc[n++]='n';continue;}
        esc[n++]=*p;
    }
    esc[n]=0;
    char buf[40000];
    snprintf(buf,sizeof(buf),"{\"jsonrpc\":\"2.0\",\"id\":%d,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"%s\"}]}}",id,esc);
    send_raw(buf);
}

static const char *TOOLS =
 "[{\"name\":\"whoami\",\"description\":\"当前 token 对应的 GitHub 用户信息\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}},"
 "{\"name\":\"list_repos\",\"description\":\"列出当前用户的仓库\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"limit\":{\"type\":\"number\"}}}},"
 "{\"name\":\"search_repos\",\"description\":\"搜索仓库\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"q\":{\"type\":\"string\"}},\"required\":[\"q\"]}},"
 "{\"name\":\"get_repo\",\"description\":\"读取仓库详情\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"owner\":{\"type\":\"string\"},\"repo\":{\"type\":\"string\"}},\"required\":[\"owner\",\"repo\"]}},"
 "{\"name\":\"create_issue\",\"description\":\"给仓库创建 issue\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"owner\":{\"type\":\"string\"},\"repo\":{\"type\":\"string\"},\"title\":{\"type\":\"string\"},\"body\":{\"type\":\"string\"}},\"required\":[\"owner\",\"repo\",\"title\"]}}]";

int main(void){
    const char *token=getenv("GITHUB_TOKEN");
    char line[131072];
    logmsg("ready (github manager)");
    while(fgets(line,sizeof(line),stdin)){
        int id=1; const char*ip=strstr(line,"\"id\""); if(ip)id=atoi(strchr(ip,':')+1);
        if(strstr(line,"\"method\":\"initialize\"")||strstr(line,"\"method\": \"initialize\"")){
            char b[512];
            snprintf(b,sizeof(b),"{\"jsonrpc\":\"2.0\",\"id\":%d,\"result\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"cocoon-github\",\"version\":\"1.0\"}}}",id);
            send_raw(b); continue;
        }
        if(strstr(line,"\"method\":\"tools/list\"")||strstr(line,"\"method\": \"tools/list\"")){
            char b[20000];
            snprintf(b,sizeof(b),"{\"jsonrpc\":\"2.0\",\"id\":%d,\"result\":{\"tools\":%s}}",id,TOOLS);
            send_raw(b); continue;
        }
        if(strstr(line,"\"method\":\"ping\"")||strstr(line,"\"method\": \"ping\"")){
            char b[128]; snprintf(b,sizeof(b),"{\"jsonrpc\":\"2.0\",\"id\":%d,\"result\":{}}",id); send_raw(b); continue;
        }
        if(!(strstr(line,"\"method\":\"tools/call\"")||strstr(line,"\"method\": \"tools/call\"")))continue;
        char name[128]={0}; json_str(line,"name",name,sizeof(name));
        char url[2048]={0}; char bodyjson[8192]={0}; char out[65536]={0};
        if(!token||!token[0]){ reply_text(id,"错误：请先让 AI 传入 GITHUB_TOKEN（GitHub 访问令牌）"); continue; }
        if(strcmp(name,"whoami")==0) snprintf(url,sizeof(url),"https://api.github.com/user");
        else if(strcmp(name,"list_repos")==0) snprintf(url,sizeof(url),"https://api.github.com/user/repos?sort=updated&per_page=30");
        else if(strcmp(name,"search_repos")==0){char q[512]={0};json_str(line,"q",q,sizeof(q));snprintf(url,sizeof(url),"https://api.github.com/search/repositories?q=%s&per_page=20",q);}
        else if(strcmp(name,"get_repo")==0){char o[128]={0},r[128]={0};json_str(line,"owner",o,sizeof(o));json_str(line,"repo",r,sizeof(r));snprintf(url,sizeof(url),"https://api.github.com/repos/%s/%s",o,r);}
        else if(strcmp(name,"create_issue")==0){
            char o[128]={0},r[128]={0},t[512]={0},bd[2048]={0};
            json_str(line,"owner",o,sizeof(o));json_str(line,"repo",r,sizeof(r));json_str(line,"title",t,sizeof(t));json_str(line,"body",bd,sizeof(bd));
            snprintf(url,sizeof(url),"https://api.github.com/repos/%s/%s/issues",o,r);
            snprintf(bodyjson,sizeof(bodyjson),"{\"title\":\"%s\",\"body\":\"%s\"}",t,bd);
        } else { reply_text(id,"未知工具"); continue; }
        if(bodyjson[0]) curl_post(url,token,bodyjson,out,sizeof(out));
        else { char*res=curl_get(url,token); if(res){snprintf(out,sizeof(out),"%s",res);free(res);} }
        reply_text(id, out[0] ? out : "(空响应，检查 token 是否有效)");
    }
    return 0;
}