# 把本地打好补丁的后端二进制叠进官方镜像（原层不动，无需 BuildKit 前端）
FROM leolitaly/mdc-ngi:latest

USER 0:0

COPY .build/mdc-ngi.patched /opt/mdc/builtin/backend/mdc-ngi
RUN chmod 755 /opt/mdc/builtin/backend/mdc-ngi && \
    ls -l /opt/mdc/builtin/backend/mdc-ngi
