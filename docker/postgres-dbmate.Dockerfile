FROM amacneil/dbmate:2 AS dbmate_src

FROM postgres:19
COPY --from=dbmate_src /usr/local/bin/dbmate /usr/local/bin/dbmate
ENTRYPOINT ["/usr/local/bin/dbmate"]
